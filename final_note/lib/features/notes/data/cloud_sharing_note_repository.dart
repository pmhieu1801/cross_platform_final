import 'dart:async';

import '../../../models/note.dart';
import '../application/note_password_security.dart';
import '../domain/note_repository.dart';
import 'firestore_note_sharing.dart';
import 'local_note_repository.dart';

/// Keeps private notes local and uses Firestore as the source for published text.
class CloudSharingNoteRepository extends LocalNoteRepository {
  CloudSharingNoteRepository(this._sharing);

  final FirestoreNoteSharing _sharing;
  final Map<String, Map<String, Note>> _ownedByUid = {};

  List<Note> _merge(String uid, List<Note> local) {
    final owned = _ownedByUid[uid] ?? {};
    return sortNotes([
      for (final note in local)
        if (!note.cloudPublished && !owned.containsKey(note.id))
          note.copyWith(shares: const []),
      ...owned.values,
    ]);
  }

  @override
  Stream<List<Note>> watchNotes(String uid) {
    return Stream.multi((output) {
      List<Note>? localNotes;
      void emit() {
        final local = localNotes;
        if (local != null) output.add(_merge(uid, local));
      }

      final local = super.watchNotes(uid).listen((notes) {
        localNotes = notes;
        emit();
      }, onError: output.addError);
      final cloud = _sharing
          .watchOwned(uid)
          .listen(
            (notes) {
              _ownedByUid[uid] = {for (final note in notes) note.id: note};
              emit();
            },
            onError: (Object _) {
              // Private notes remain usable if the cloud is unavailable.
            },
          );
      output.onCancel = () async {
        await local.cancel();
        await cloud.cancel();
      };
    });
  }

  @override
  Future<List<Note>> listNotes(String uid) async =>
      _merge(uid, await super.listNotes(uid));

  @override
  Stream<List<Note>> watchSharedWithMe(String uid, {String? email}) =>
      _sharing.watchReceived(uid);

  @override
  Future<List<Note>> listSharedWithMe(String uid, {String? email}) =>
      _sharing.received(uid);

  Future<Note> _findOwned(String uid, String id) async {
    final cached = _ownedByUid[uid]?[id];
    if (cached != null) return cached;
    final shared = await _sharing.owned(uid, id);
    if (shared != null) return shared;
    for (final note in await super.listNotes(uid)) {
      if (note.id == id) return note;
    }
    throw const NoteFailure('Only the note owner can manage sharing.');
  }

  Future<Note?> _findLocal(String uid, String id) async {
    for (final note in await super.listNotes(uid)) {
      if (note.id == id) return note;
    }
    return null;
  }

  @override
  Future<Note> saveNote(String uid, Note note) async {
    final ownerUid = note.ownerUid;
    if (ownerUid != null && ownerUid != uid) {
      return _sharing.updateText(uid, note);
    }
    final published =
        _ownedByUid[uid]?[note.id] ??
        (note.cloudPublished ? await _sharing.owned(uid, note.id) : null);
    if (note.cloudPublished && published == null) {
      throw const NoteFailure('This shared note is no longer available.');
    }
    if (published != null) {
      if (!published.isShared && note.attachments.isNotEmpty) {
        final saved = await super.saveNote(
          uid,
          note.copyWith(shares: const [], cloudPublished: false),
        );
        await _sharing.remove(uid, note.id, requireNoRecipients: true);
        _ownedByUid[uid]?.remove(note.id);
        return saved;
      }
      return _sharing.updateText(uid, note.copyWith(ownerUid: uid));
    }
    return super.saveNote(uid, note.copyWith(shares: const []));
  }

  @override
  Future<Note> shareNote(
    String ownerUid,
    String noteId, {
    required String recipientEmail,
    required NoteSharePermission permission,
    String? ownerEmail,
  }) async {
    final note = await _findOwned(ownerUid, noteId);
    final saved = await _sharing.grant(
      ownerUid,
      note,
      recipientEmail: recipientEmail,
      permission: permission,
      updating: false,
    );
    _ownedByUid.putIfAbsent(ownerUid, () => {})[noteId] = saved;
    if (!note.cloudPublished) {
      // Prevent a stale private copy from shadowing a published note on restart.
      try {
        await super.saveNote(ownerUid, saved);
      } on Exception {
        // Firestore has already confirmed the share and remains authoritative.
      }
    }
    return saved;
  }

  @override
  Future<Note> updateSharePermission(
    String ownerUid,
    String noteId, {
    required String recipientEmail,
    required NoteSharePermission permission,
  }) async {
    final note = await _findOwned(ownerUid, noteId);
    final saved = await _sharing.grant(
      ownerUid,
      note,
      recipientEmail: recipientEmail,
      permission: permission,
      updating: true,
    );
    _ownedByUid.putIfAbsent(ownerUid, () => {})[noteId] = saved;
    return saved;
  }

  @override
  Future<Note> revokeShare(
    String ownerUid,
    String noteId, {
    required String recipientEmail,
  }) async {
    final saved = await _sharing.revoke(ownerUid, noteId, recipientEmail);
    _ownedByUid.putIfAbsent(ownerUid, () => {})[noteId] = saved;
    return saved;
  }

  @override
  Future<Note> togglePin(String uid, String noteId, {DateTime? now}) async {
    if ((_ownedByUid[uid]?.containsKey(noteId) ?? false) ||
        (await _findLocal(uid, noteId))?.cloudPublished == true) {
      return _sharing.togglePin(uid, noteId, now: now);
    }
    return super.togglePin(uid, noteId, now: now);
  }

  @override
  Future<void> deleteNote(String uid, String noteId) async {
    final local = await _findLocal(uid, noteId);
    final published =
        _ownedByUid[uid]?[noteId] ??
        (local == null || local.cloudPublished
            ? await _sharing.owned(uid, noteId)
            : null);
    if (published != null) {
      await _sharing.remove(uid, noteId);
      _ownedByUid[uid]?.remove(noteId);
    }
    await super.deleteNote(uid, noteId);
  }

  @override
  Future<Note> enableNotePassword(
    String uid,
    String noteId, {
    required String password,
    required String confirmPassword,
  }) async {
    NotePasswordSecurity.validateNewPassword(
      password: password,
      confirmPassword: confirmPassword,
    );
    final local = await _findLocal(uid, noteId);
    final published =
        _ownedByUid[uid]?[noteId] ??
        (local == null || local.cloudPublished
            ? await _sharing.owned(uid, noteId)
            : null);
    if (published != null) {
      if (published.isShared) {
        throw const NoteFailure(
          'Remove every recipient before locking this note.',
        );
      }
      await super.saveNote(uid, published.copyWith(cloudPublished: false));
      await _sharing.remove(uid, noteId, requireNoRecipients: true);
      _ownedByUid[uid]?.remove(noteId);
    }
    return super.enableNotePassword(
      uid,
      noteId,
      password: password,
      confirmPassword: confirmPassword,
    );
  }
}
