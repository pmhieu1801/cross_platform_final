import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:final_note/features/notes/data/cloud_sharing_note_repository.dart';
import 'package:final_note/features/notes/data/firestore_note_sharing.dart';
import 'package:final_note/models/note.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:integration_test/integration_test.dart';

const _project = 'demo-noteflow';
const _host = '127.0.0.1';
const _timeout = Duration(seconds: 30);

Future<FirebaseApp> _connect(String name) async {
  final app = await Firebase.initializeApp(
    name: name,
    options: const FirebaseOptions(
      apiKey: 'fake-api-key',
      appId: '1:123456:web:0000000000000000',
      messagingSenderId: '123456',
      projectId: _project,
      authDomain: '$_project.firebaseapp.com',
    ),
  );
  await FirebaseAuth.instanceFor(app: app).useAuthEmulator(_host, 9099);
  FirebaseFirestore.instanceFor(app: app).useFirestoreEmulator(_host, 8080);
  return app;
}

Future<User> _register(FirebaseAuth auth, String email) async {
  final session = await auth.createUserWithEmailAndPassword(
    email: email,
    password: 'EmulatorOnly900!',
  );
  return session.user!;
}

Future<void> _verify(FirebaseAuth auth) async {
  final user = auth.currentUser!;
  await user.sendEmailVerification();
  final endpoint = Uri.http(
    '$_host:9099',
    '/emulator/v1/projects/$_project/oobCodes',
  );
  final response = await http.get(endpoint).timeout(_timeout);
  expect(response.statusCode, 200);
  final body = jsonDecode(response.body) as Map<String, dynamic>;
  final entry = (body['oobCodes'] as List)
      .cast<Map<String, dynamic>>()
      .lastWhere(
        (item) =>
            item['email'] == user.email &&
            item['requestType'] == 'VERIFY_EMAIL',
      );
  await auth.applyActionCode(entry['oobCode'] as String);
  await user.reload();
  await auth.currentUser!.getIdToken(true);
  expect(auth.currentUser!.emailVerified, isTrue);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  final denied = throwsA(
    isA<FirebaseException>().having(
      (error) => error.code,
      'code',
      'permission-denied',
    ),
  );

  testWidgets('two Firebase sessions share, edit and revoke a text note', (
    _,
  ) async {
    final run = DateTime.now().microsecondsSinceEpoch;
    final ownerApp = await _connect('share-owner-$run');
    final readerApp = await _connect('share-reader-$run');
    final outsiderApp = await _connect('share-outsider-$run');
    final ownerAuth = FirebaseAuth.instanceFor(app: ownerApp);
    final readerAuth = FirebaseAuth.instanceFor(app: readerApp);
    final outsiderAuth = FirebaseAuth.instanceFor(app: outsiderApp);
    final ownerStore = FirebaseFirestore.instanceFor(app: ownerApp);
    final readerStore = FirebaseFirestore.instanceFor(app: readerApp);
    final outsiderStore = FirebaseFirestore.instanceFor(app: outsiderApp);
    final owner = await _register(ownerAuth, 'share-owner-$run@example.test');
    final reader = await _register(
      readerAuth,
      'share-reader-$run@example.test',
    );
    await _register(outsiderAuth, 'share-outsider-$run@example.test');
    await _verify(outsiderAuth);
    final ownerRepo = CloudSharingNoteRepository(
      FirestoreNoteSharing(ownerStore, ownerAuth),
    );
    final readerRepo = CloudSharingNoteRepository(
      FirestoreNoteSharing(readerStore, readerAuth),
    );
    addTearDown(ownerRepo.dispose);
    addTearDown(readerRepo.dispose);
    final note = await ownerRepo.saveNote(
      owner.uid,
      Note(
        id: 'cloud-note-$run',
        title: 'Shared release note',
        content: 'Owner draft',
        labels: const ['project'],
        colorIndex: 0,
        updatedAt: DateTime.now(),
      ),
    );
    const origin = GetOptions(source: Source.server);
    final documentId = '${owner.uid}~${note.id}';
    final readerDoc = readerStore.collection('sharedNotes').doc(documentId);
    final outsiderDoc = outsiderStore.collection('sharedNotes').doc(documentId);
    await ownerRepo.shareNote(
      owner.uid,
      note.id,
      recipientEmail: reader.email!,
      permission: NoteSharePermission.readOnly,
    );
    await expectLater(readerDoc.get(origin), denied);
    await _verify(readerAuth);
    final shared = await readerRepo
        .watchSharedWithMe(reader.uid)
        .firstWhere((notes) => notes.any((entry) => entry.id == note.id))
        .timeout(_timeout);
    final received = shared.singleWhere((entry) => entry.id == note.id);
    expect(received.content, 'Owner draft');
    expect(received.canEdit(uid: reader.uid, email: reader.email), isFalse);
    await expectLater(
      readerDoc.update({
        'content': 'Unauthorized edit',
        'updatedAt': FieldValue.serverTimestamp(),
      }),
      denied,
    );
    await expectLater(outsiderDoc.get(origin), denied);

    await ownerRepo.updateSharePermission(
      owner.uid,
      note.id,
      recipientEmail: reader.email!,
      permission: NoteSharePermission.edit,
    );
    final editable = (await readerRepo.listSharedWithMe(reader.uid))
        .singleWhere((entry) => entry.id == note.id);
    expect(editable.canEdit(uid: reader.uid, email: reader.email), isTrue);
    await expectLater(readerDoc.update({'recipients': <String>[]}), denied);
    await readerRepo.saveNote(
      reader.uid,
      editable.copyWith(content: 'Edited by recipient'),
    );
    final ownerNotes = await ownerRepo
        .watchNotes(owner.uid)
        .firstWhere(
          (notes) => notes.any(
            (entry) =>
                entry.id == note.id && entry.content == 'Edited by recipient',
          ),
        )
        .timeout(_timeout);
    expect(
      ownerNotes.singleWhere((entry) => entry.id == note.id).isShared,
      true,
    );

    await ownerRepo.revokeShare(
      owner.uid,
      note.id,
      recipientEmail: reader.email!,
    );
    expect(await readerRepo.listSharedWithMe(reader.uid), isEmpty);
    await expectLater(readerDoc.get(origin), denied);
    await expectLater(
      readerDoc.update({
        'content': 'Edit after revoke',
        'updatedAt': FieldValue.serverTimestamp(),
      }),
      denied,
    );
    await ownerRepo.deleteNote(owner.uid, note.id);
    expect(
      await ownerStore
          .collection('sharedNotes')
          .doc(documentId)
          .get(origin)
          .then((snapshot) => snapshot.exists),
      isFalse,
    );
  }, timeout: const Timeout(Duration(minutes: 3)));
}
