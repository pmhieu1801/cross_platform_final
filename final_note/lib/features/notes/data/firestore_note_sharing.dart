import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';

import '../../../models/note.dart';
import '../domain/note_repository.dart';

/// Publishes only the text and presentation fields of explicitly shared notes.
class FirestoreNoteSharing {
  FirestoreNoteSharing(this._firestore, this._auth);

  final FirebaseFirestore _firestore;
  final FirebaseAuth _auth;

  CollectionReference<Map<String, dynamic>> get _notes =>
      _firestore.collection('sharedNotes');

  DocumentReference<Map<String, dynamic>> _document(
    String ownerUid,
    String id,
  ) => _notes.doc('$ownerUid~$id');

  User _requireUser(String uid) {
    final user = _auth.currentUser;
    if (user == null || user.uid != uid) {
      throw const NoteFailure('Your signed-in account changed. Try again.');
    }
    return user;
  }

  Stream<List<Note>> watchOwned(String uid) {
    _requireUser(uid);
    return _notes
        .where('ownerUid', isEqualTo: uid)
        .snapshots(includeMetadataChanges: true)
        .where((snapshot) => !snapshot.metadata.isFromCache)
        .map((snapshot) => snapshot.docs.map(_decode).toList());
  }

  Stream<List<Note>> watchReceived(String uid) async* {
    final email = await _verifiedEmail(uid);
    if (email == null) {
      yield const [];
      return;
    }
    yield* _receivedQuery(email)
        .snapshots(includeMetadataChanges: true)
        .map((snapshot) {
          if (snapshot.metadata.isFromCache || _auth.currentUser?.uid != uid) {
            return const <Note>[];
          }
          return sortNotes(snapshot.docs.map(_decode));
        });
  }

  Future<List<Note>> received(String uid) async {
    final email = await _verifiedEmail(uid);
    if (email == null) return const [];
    final snapshot = await _receivedQuery(email)
        .get(const GetOptions(source: Source.server));
    _requireUser(uid);
    return sortNotes(snapshot.docs.map(_decode));
  }

  Query<Map<String, dynamic>> _receivedQuery(String email) =>
      _notes.where('recipients', arrayContains: email);

  Future<String?> _verifiedEmail(String uid) async {
    final recipient = _requireUser(uid);
    final email = recipient.email?.trim().toLowerCase();
    if (email == null || email.isEmpty || !recipient.emailVerified) return null;
    // A user may have just opened the verification link and reloaded their
    // profile. Refresh the token used by Rules before subscribing to the inbox.
    final token = await recipient.getIdTokenResult();
    if (token.claims?['email_verified'] != true) {
      await recipient.getIdToken(true);
    }
    _requireUser(uid);
    return email;
  }

  Future<Note?> owned(String uid, String id) async {
    _requireUser(uid);
    final snapshot = await _document(
      uid,
      id,
    ).get(const GetOptions(source: Source.server));
    _requireUser(uid);
    return snapshot.exists ? _decode(snapshot) : null;
  }

  Future<Note> grant(
    String uid,
    Note note, {
    required String recipientEmail,
    required NoteSharePermission permission,
    required bool updating,
  }) {
    final ownerEmail = _requireUser(uid).email?.trim().toLowerCase();
    final email = recipientEmail.trim().toLowerCase();
    if (!RegExp(r'^[^\s@/]+@[^\s@/]+\.[^\s@/]+$').hasMatch(email) ||
        email.length > 254) {
      throw const NoteFailure('Enter a valid recipient email address.');
    }
    if (email == ownerEmail) {
      throw const NoteFailure('You cannot share a note with yourself.');
    }
    if (note.isPasswordProtected || note.attachments.isNotEmpty) {
      throw const NoteFailure(
        'Cloud sharing is available for text notes without a password or attachments.',
      );
    }
    final document = _document(uid, note.id);
    return _firestore.runTransaction((transaction) async {
      final snapshot = await transaction.get(document);
      _requireUser(uid);
      final current = snapshot.exists
          ? _decode(snapshot)
          : note.copyWith(
              ownerUid: uid,
              ownerEmail: ownerEmail,
              shares: const [],
            );
      final shares = [
        for (final entry in current.shares)
          if (entry.normalizedRecipientEmail != email) entry,
      ];
      if (updating != (shares.length != current.shares.length)) {
        throw NoteFailure(
          updating
              ? 'This email no longer has access to the note.'
              : 'This note is already shared with that email address.',
        );
      }
      if (shares.length >= 20) {
        throw const NoteFailure('A note can be shared with up to 20 accounts.');
      }
      shares.add(
        NoteShareEntry(
          recipientEmail: email,
          permission: permission,
          sharedAt: DateTime.now(),
          sharedByEmail: ownerEmail ?? '',
          sharedByUid: uid,
        ),
      );
      final next = current.copyWith(
        shares: shares,
        syncStatus: NoteSyncStatus.synced,
        cloudPublished: true,
      );
      if (snapshot.exists) {
        transaction.update(document, _access(next.shares));
      } else {
        transaction.set(document, {
          'ownerUid': uid,
          'ownerEmail': ownerEmail ?? '',
          'noteId': note.id,
          'createdAt': FieldValue.serverTimestamp(),
          ..._access(shares),
          ..._text(next),
          ..._pin(next),
        });
      }
      return next;
    });
  }

  Future<Note> revoke(String uid, String id, String recipientEmail) {
    return _changeExisting(uid, uid, id, (transaction, document, current) {
      final email = recipientEmail.trim().toLowerCase();
      final shares = current.shares
          .where((entry) => entry.normalizedRecipientEmail != email)
          .toList();
      if (shares.length == current.shares.length) {
        throw const NoteFailure('This email no longer has access to the note.');
      }
      transaction.update(document, _access(shares));
      return current.copyWith(shares: shares);
    });
  }

  Future<Note> updateText(String uid, Note draft) {
    if (draft.isPasswordProtected || draft.attachments.isNotEmpty) {
      throw const NoteFailure(
        'Remove sharing before adding a password or attachments.',
      );
    }
    return _changeExisting(uid, draft.ownerUid!, draft.id, (
      transaction,
      document,
      current,
    ) {
      final user = _requireUser(uid);
      if (!current.canEdit(uid: uid, email: user.email)) {
        throw const NoteFailure('You only have read-only access to this note.');
      }
      final next = current.copyWith(
        title: draft.title,
        content: draft.content,
        labels: draft.labels,
        colorIndex: draft.colorIndex,
        updatedAt: DateTime.now(),
      );
      transaction.update(document, _text(next));
      return next;
    });
  }

  Future<Note> togglePin(String uid, String id, {DateTime? now}) {
    return _changeExisting(uid, uid, id, (transaction, document, current) {
      final next = current.copyWith(
        isPinned: !current.isPinned,
        pinnedAt: now ?? DateTime.now(),
        clearPinnedAt: current.isPinned,
      );
      transaction.update(document, _pin(next));
      return next;
    });
  }

  Future<void> remove(
    String uid,
    String id, {
    bool requireNoRecipients = false,
  }) {
    return _changeExisting(uid, uid, id, (transaction, document, current) {
      if (requireNoRecipients && current.isShared) {
        throw const NoteFailure(
          'Remove every recipient before locking this note.',
        );
      }
      transaction.delete(document);
    });
  }

  Future<T> _changeExisting<T>(
    String uid,
    String ownerUid,
    String id,
    T Function(Transaction, DocumentReference<Map<String, dynamic>>, Note)
    change,
  ) {
    _requireUser(uid);
    final document = _document(ownerUid, id);
    return _firestore.runTransaction((transaction) async {
      final snapshot = await transaction.get(document);
      _requireUser(uid);
      if (!snapshot.exists) {
        throw const NoteFailure('This shared note is no longer available.');
      }
      return change(transaction, document, _decode(snapshot));
    });
  }

  static Map<String, dynamic> _access(List<NoteShareEntry> shares) => {
    'recipients': shares
        .map((entry) => entry.normalizedRecipientEmail)
        .toList(),
    'editors': [
      for (final entry in shares)
        if (entry.permission == NoteSharePermission.edit)
          entry.normalizedRecipientEmail,
    ],
  };

  static Map<String, dynamic> _text(Note note) => {
    'title': note.title,
    'content': note.content,
    'labels': note.labels,
    'colorIndex': note.colorIndex,
    'updatedAt': FieldValue.serverTimestamp(),
  };

  static Map<String, dynamic> _pin(Note note) => {
    'isPinned': note.isPinned,
    'pinnedAt': note.pinnedAt == null
        ? null
        : Timestamp.fromDate(note.pinnedAt!),
  };

  static Note _decode(DocumentSnapshot<Map<String, dynamic>> snapshot) {
    final fields = snapshot.data()!;
    final editors = (fields['editors'] as List).whereType<String>().toSet();
    final recipients = (fields['recipients'] as List).whereType<String>();
    final ownerUid = fields['ownerUid'] as String;
    final ownerEmail = fields['ownerEmail'] as String;
    final updated = (fields['updatedAt'] as Timestamp?)?.toDate();
    final sharedAt = (fields['createdAt'] as Timestamp?)?.toDate();
    return Note(
      id: fields['noteId'] as String,
      title: fields['title'] as String,
      content: fields['content'] as String,
      labels: (fields['labels'] as List).whereType<String>().toList(),
      colorIndex: (fields['colorIndex'] as num).toInt(),
      updatedAt: updated ?? sharedAt ?? DateTime.fromMillisecondsSinceEpoch(0),
      ownerUid: ownerUid,
      ownerEmail: ownerEmail,
      isPinned: fields['isPinned'] as bool,
      pinnedAt: (fields['pinnedAt'] as Timestamp?)?.toDate(),
      syncStatus: NoteSyncStatus.synced,
      cloudPublished: true,
      shares: [
        for (final email in recipients)
          NoteShareEntry(
            recipientEmail: email,
            permission: editors.contains(email)
                ? NoteSharePermission.edit
                : NoteSharePermission.readOnly,
            sharedByEmail: ownerEmail,
            sharedByUid: ownerUid,
            sharedAt:
                sharedAt ?? updated ?? DateTime.fromMillisecondsSinceEpoch(0),
          ),
      ],
    );
  }
}
