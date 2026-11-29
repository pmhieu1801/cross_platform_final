import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../features/auth/domain/auth_repository.dart';
import '../features/notes/application/note_password_security.dart';
import '../features/notes/domain/note_repository.dart';
import '../features/preferences/domain/user_preferences.dart';
import '../models/note.dart';
import '../services/note_storage.dart';
import '../theme/theme.dart';
import '../widgets/widgets.dart';
import 'note_editor_sheet.dart';

part 'quick_settings_panel.dart';

enum _NotesSection { all, pinned, shared }

enum _NotesLayout { grid, list }

class NotesHomeScreen extends StatefulWidget {
  const NotesHomeScreen({
    super.key,
    this.initialNotes,
    this.notes,
    this.sharedNotes,
    this.labels,
    this.isLoading = false,
    this.errorMessage,
    this.onRetry,
    this.user,
    this.avatarBytes,
    this.onPickAvatar,
    this.onRemoveAvatar,
    this.verificationBanner,
    this.authBusy = false,
    this.authError,
    this.onLogout,
    this.onChangePassword,
    this.onProfile,
    this.onPreferences,
    this.themeMode,
    this.onThemeModeChanged,
    this.viewMode,
    this.onViewModeChanged,
    this.viewModeEnabled = true,
    this.preferencesError,
    this.noteFontScale = 1,
    this.onNoteFontScaleChanged,
    this.onSaveNote,
    this.onDeleteNote,
    this.onTogglePin,
    this.onAddLabel,
    this.onRenameLabel,
    this.onDeleteLabel,
    this.onEnableNotePassword,
    this.onVerifyNotePassword,
    this.onChangeNotePassword,
    this.onDisableNotePassword,
    this.isNoteUnlocked,
    this.onLockNoteSession,
    this.onShareNote,
    this.onUpdateSharePermission,
    this.onRevokeShare,
    this.onSynchronizeNotes,
    this.editorDebounceDuration = const Duration(milliseconds: 400),
  });

  /// Used when [NotesHomeScreen] is mounted standalone without external state.
  final List<Note>? initialNotes;

  /// Externally managed notes (e.g. from Riverpod [accountNotesStreamProvider]).
  final List<Note>? notes;

  /// Externally managed notes shared WITH the active account (R25, R26).
  final List<Note>? sharedNotes;

  /// Externally managed label catalog (e.g. from [accountLabelsStreamProvider]).
  final List<String>? labels;

  final bool isLoading;
  final String? errorMessage;
  final VoidCallback? onRetry;

  /// Authenticated user metadata for `/home` header & verification banner.
  final AuthUser? user;
  final Uint8List? avatarBytes;
  final Future<String?> Function(Uint8List bytes)? onPickAvatar;
  final Future<String?> Function()? onRemoveAvatar;
  final Widget? verificationBanner;
  final bool authBusy;
  final String? authError;
  final VoidCallback? onLogout;
  final VoidCallback? onChangePassword;
  final VoidCallback? onProfile;
  final VoidCallback? onPreferences;

  /// Optional controlled theme & settings supplied by M1.
  final PreferenceThemeMode? themeMode;
  final ValueChanged<PreferenceThemeMode>? onThemeModeChanged;
  final NotesViewMode? viewMode;
  final ValueChanged<NotesViewMode>? onViewModeChanged;
  final bool viewModeEnabled;
  final String? preferencesError;
  final double noteFontScale;
  final ValueChanged<double>? onNoteFontScaleChanged;

  /// External persistence callbacks. When omitted, mutations update local state.
  final Future<Note?> Function(Note note, {required bool isAutosave})?
  onSaveNote;
  final Future<bool> Function(String noteId)? onDeleteNote;
  final Future<Note?> Function(String noteId)? onTogglePin;
  final Future<String?> Function(String name)? onAddLabel;
  final Future<String?> Function(String oldName, String newName)? onRenameLabel;
  final Future<String?> Function(String name)? onDeleteLabel;

  /// Individual note password protection callbacks (R23, R24).
  final Future<({Note? note, String? error})> Function(
    String noteId,
    String password,
    String confirmPassword,
  )?
  onEnableNotePassword;

  final Future<String?> Function(String noteId, String password)?
  onVerifyNotePassword;

  final Future<({Note? note, String? error})> Function(
    String noteId,
    String currentPassword,
    String newPassword,
    String confirmNewPassword,
  )?
  onChangeNotePassword;

  final Future<({Note? note, String? error})> Function(
    String noteId,
    String currentPassword,
  )?
  onDisableNotePassword;

  final bool Function(String noteId)? isNoteUnlocked;
  final void Function(String noteId)? onLockNoteSession;

  /// Note sharing callbacks (R25, R26).
  final Future<({Note? note, String? error})> Function(
    String noteId,
    String recipientEmail,
    NoteSharePermission permission,
  )?
  onShareNote;

  final Future<({Note? note, String? error})> Function(
    String noteId,
    String recipientEmail,
    NoteSharePermission permission,
  )?
  onUpdateSharePermission;

  final Future<({Note? note, String? error})> Function(
    String noteId,
    String recipientEmail,
  )?
  onRevokeShare;

  /// Offline synchronization callback (R31).
  final Future<String?> Function({bool simulateOfflineFailure})?
  onSynchronizeNotes;

  final Duration editorDebounceDuration;

  @override
  State<NotesHomeScreen> createState() => _NotesHomeScreenState();
}

class _NotesHomeScreenState extends State<NotesHomeScreen> {
  late final List<Note> _localNotes;
  late Set<String> _localLabelCatalog;
  final _searchController = TextEditingController();
  _NotesSection _section = _NotesSection.all;
  _NotesLayout _localLayout = _NotesLayout.grid;
  _NotesLayout get _layout => widget.viewMode == null
      ? _localLayout
      : widget.viewMode == NotesViewMode.grid
      ? _NotesLayout.grid
      : _NotesLayout.list;
  String? _selectedLabel;
  String _query = '';

  /// Currently open note in the desktop side-by-side editor (`null` if closed).
  Note? _activeEditorNote;
  ValueNotifier<Note?>? _sharedSheetNote;
  bool _isCreatingNew = false;
  int _editorSessionCounter = 0;
  String _editorSessionKey = 'editor-session-0';
  final Set<String> _localUnlockedNoteIds = <String>{};
  bool _offlineMode = false;
  bool _syncing = false;
  String? _syncFeedback;

  @override
  void initState() {
    super.initState();
    _localNotes = List<Note>.of(widget.initialNotes ?? createDemoNotes());
    _localLabelCatalog = _localNotes.expand((note) => note.labels).toSet();
    if (widget.initialNotes == null && widget.notes == null) {
      _loadPersistedNotes();
    }
  }

  Future<void> _loadPersistedNotes() async {
    final saved = await NoteStorage.loadNotes();
    if (!mounted) return;
    setState(() {
      _localNotes
        ..clear()
        ..addAll(saved);
      _localLabelCatalog = _localNotes.expand((note) => note.labels).toSet();
    });
  }

  @override
  void didUpdateWidget(covariant NotesHomeScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    final sheet = _sharedSheetNote;
    final shared = sheet?.value;
    if (sheet != null && shared != null && widget.sharedNotes != null) {
      final latest = _findOpenNote(widget.sharedNotes!, shared);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && identical(_sharedSheetNote, sheet)) sheet.value = latest;
      });
    }
    final active = _activeEditorNote;
    if (active != null &&
        (widget.notes != null || widget.sharedNotes != null)) {
      final combined = <Note>[
        ...(widget.notes ?? const <Note>[]),
        ...(widget.sharedNotes ?? const <Note>[]),
      ];
      final latest = _findOpenNote(combined, active);
      if (latest == null) {
        // The note was deleted or share access was revoked in real time (R26).
        _activeEditorNote = null;
        _isCreatingNew = false;
      } else {
        _activeEditorNote = latest;
      }
    }
  }

  Note? _findOpenNote(List<Note> notes, Note active) {
    for (final note in notes) {
      if (note.id == active.id && note.ownerUid == active.ownerUid) return note;
    }
    return null;
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _persistLocalNotes() async {
    await NoteStorage.saveNotes(_localNotes);
  }

  List<Note> get _allNotes => widget.notes ?? _localNotes;

  List<Note> get _sharedWithMeNotes => widget.sharedNotes ?? const <Note>[];

  NoteShareEntry? _viewerShareEntry(Note note) {
    if (widget.user == null) {
      // In standalone tests without user, a note with ownerUid != null and a
      // share entry is treated as shared with the first share recipient.
      if (note.ownerUid != null && note.shares.isNotEmpty) {
        return note.shares.first;
      }
      return null;
    }
    if (note.ownerUid == widget.user!.uid) return null;
    return note.shareFor(uid: widget.user!.uid, email: widget.user!.email);
  }

  bool _isReadOnlyForViewer(Note? note) {
    if (note == null) return false;
    final entry = _viewerShareEntry(note);
    if (entry == null) return false;
    return entry.permission == NoteSharePermission.readOnly;
  }

  List<String> get _labels {
    if (widget.labels != null) {
      final merged = {
        ...widget.labels!,
        ..._allNotes.expand((n) => n.labels),
      }.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
      return merged;
    }
    final merged = {
      ..._localLabelCatalog,
      ..._localNotes.expand((note) => note.labels),
    }.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return merged;
  }

  bool _isNoteUnlocked(Note note) {
    if (!note.isPasswordProtected) return true;
    if (_localUnlockedNoteIds.contains(note.id)) return true;
    return widget.isNoteUnlocked?.call(note.id) ?? false;
  }

  List<Note> get _visibleNotes {
    final query = _query.trim().toLowerCase();
    final source = _section == _NotesSection.shared
        ? _sharedWithMeNotes
        : _allNotes;
    final filtered = source.where((note) {
      final matchesSection =
          _section == _NotesSection.all ||
          _section == _NotesSection.shared ||
          note.isPinned;
      final matchesLabel =
          _selectedLabel == null || note.labels.contains(_selectedLabel);
      final canSearchContent = _isNoteUnlocked(note);
      final matchesQuery =
          query.isEmpty ||
          note.title.toLowerCase().contains(query) ||
          (canSearchContent && note.content.toLowerCase().contains(query)) ||
          note.labels.any((label) => label.toLowerCase().contains(query));
      return matchesSection && matchesLabel && matchesQuery;
    });
    return sortNotes(filtered);
  }

  Future<Note?> _saveNote(Note draft, {required bool isAutosave}) async {
    if (widget.onSaveNote != null) {
      final saved = await widget.onSaveNote!(draft, isAutosave: isAutosave);
      if (saved != null &&
          mounted &&
          (_isCreatingNew || _activeEditorNote != null)) {
        setState(() {
          _activeEditorNote = saved;
          _isCreatingNew = false;
        });
      }
      return saved;
    }

    setState(() {
      _localLabelCatalog.addAll(draft.labels);
      final index = _localNotes.indexWhere((item) => item.id == draft.id);
      if (index == -1) {
        _localNotes.add(draft);
      } else {
        _localNotes[index] = draft;
      }
      if (_isCreatingNew || _activeEditorNote != null) {
        _activeEditorNote = draft;
        _isCreatingNew = false;
      }
    });
    await _persistLocalNotes();
    return draft;
  }

  Future<bool> _deleteNoteWithoutConfirm(String noteId) async {
    if (widget.onDeleteNote != null) {
      final ok = await widget.onDeleteNote!(noteId);
      if (ok && mounted && _activeEditorNote?.id == noteId) {
        setState(() {
          _activeEditorNote = null;
          _isCreatingNew = false;
        });
      }
      return ok;
    }

    setState(() {
      _localNotes.removeWhere((item) => item.id == noteId);
      if (_activeEditorNote?.id == noteId) {
        _activeEditorNote = null;
        _isCreatingNew = false;
      }
    });
    await _persistLocalNotes();
    return true;
  }

  Future<void> _confirmAndDelete(Note note) async {
    if (note.isPasswordProtected && !_isNoteUnlocked(note)) {
      final unlocked = await _ensureNoteUnlocked(note);
      if (!unlocked || !mounted) return;
    }
    final confirmed = await confirmDeleteNote(context, title: note.title);
    if (!confirmed || !mounted) return;
    await _deleteNoteWithoutConfirm(note.id);
  }

  Future<bool> _ensureNoteUnlocked(Note note) async {
    if (_isNoteUnlocked(note)) return true;
    final unlocked = await showUnlockNoteDialog(
      context,
      note: note,
      onVerify: (password) => _handleVerifyNotePassword(note, password),
    );
    return unlocked;
  }

  Future<String?> _handleVerifyNotePassword(Note note, String password) async {
    if (widget.onVerifyNotePassword != null) {
      final error = await widget.onVerifyNotePassword!(note.id, password);
      if (error == null && mounted) {
        setState(() => _localUnlockedNoteIds.add(note.id));
      }
      return error;
    }
    final ok = NotePasswordSecurity.verifyPassword(
      password: password,
      salt: note.passwordSalt,
      expectedHash: note.passwordHash,
    );
    if (!ok) return 'Incorrect note password.';
    if (mounted) {
      setState(() => _localUnlockedNoteIds.add(note.id));
    }
    return null;
  }

  Future<({Note? note, String? error})> _handleEnableNotePassword(
    Note draft,
    String password,
    String confirmPassword,
  ) async {
    if (widget.onEnableNotePassword != null) {
      final res = await widget.onEnableNotePassword!(
        draft.id,
        password,
        confirmPassword,
      );
      if (res.note != null && mounted) {
        setState(() {
          _localUnlockedNoteIds.add(draft.id);
          if (_activeEditorNote?.id == draft.id) {
            _activeEditorNote = res.note;
          }
        });
      }
      return res;
    }

    try {
      final validated = NotePasswordSecurity.validateNewPassword(
        password: password,
        confirmPassword: confirmPassword,
      );
      final salt = NotePasswordSecurity.generateSalt();
      final hash = NotePasswordSecurity.hashPassword(
        password: validated,
        salt: salt,
      );
      final updated = draft.copyWith(
        passwordSalt: salt,
        passwordHash: hash,
        updatedAt: DateTime.now(),
        syncStatus: NoteSyncStatus.pending,
      );
      setState(() {
        _localUnlockedNoteIds.add(updated.id);
        final index = _localNotes.indexWhere((item) => item.id == updated.id);
        if (index == -1) {
          _localNotes.add(updated);
        } else {
          _localNotes[index] = updated;
        }
        if (_activeEditorNote?.id == updated.id) {
          _activeEditorNote = updated;
        }
      });
      await _persistLocalNotes();
      return (note: updated, error: null);
    } on NoteFailure catch (error) {
      return (note: null, error: error.message);
    }
  }

  Future<({Note? note, String? error})> _handleChangeNotePassword(
    Note draft,
    String currentPassword,
    String newPassword,
    String confirmNewPassword,
  ) async {
    if (widget.onChangeNotePassword != null) {
      final res = await widget.onChangeNotePassword!(
        draft.id,
        currentPassword,
        newPassword,
        confirmNewPassword,
      );
      if (res.note != null && mounted) {
        setState(() {
          _localUnlockedNoteIds.add(draft.id);
          if (_activeEditorNote?.id == draft.id) {
            _activeEditorNote = res.note;
          }
        });
      }
      return res;
    }

    final existingIndex = _localNotes.indexWhere((item) => item.id == draft.id);
    final source = existingIndex == -1 ? draft : _localNotes[existingIndex];
    final verified = NotePasswordSecurity.verifyPassword(
      password: currentPassword,
      salt: source.passwordSalt,
      expectedHash: source.passwordHash,
    );
    if (!verified) {
      return (note: null, error: 'Current note password is incorrect.');
    }

    try {
      final validated = NotePasswordSecurity.validateNewPassword(
        password: newPassword,
        confirmPassword: confirmNewPassword,
      );
      final newSalt = NotePasswordSecurity.generateSalt();
      final newHash = NotePasswordSecurity.hashPassword(
        password: validated,
        salt: newSalt,
      );
      final updated = source.copyWith(
        passwordSalt: newSalt,
        passwordHash: newHash,
        updatedAt: DateTime.now(),
        syncStatus: NoteSyncStatus.pending,
      );
      setState(() {
        _localUnlockedNoteIds.add(updated.id);
        if (existingIndex == -1) {
          _localNotes.add(updated);
        } else {
          _localNotes[existingIndex] = updated;
        }
        if (_activeEditorNote?.id == updated.id) {
          _activeEditorNote = updated;
        }
      });
      await _persistLocalNotes();
      return (note: updated, error: null);
    } on NoteFailure catch (error) {
      return (note: null, error: error.message);
    }
  }

  Future<({Note? note, String? error})> _handleDisableNotePassword(
    Note draft,
    String currentPassword,
  ) async {
    if (widget.onDisableNotePassword != null) {
      final res = await widget.onDisableNotePassword!(
        draft.id,
        currentPassword,
      );
      if (res.note != null && mounted) {
        setState(() {
          _localUnlockedNoteIds.remove(draft.id);
          if (_activeEditorNote?.id == draft.id) {
            _activeEditorNote = res.note;
          }
        });
      }
      return res;
    }

    final existingIndex = _localNotes.indexWhere((item) => item.id == draft.id);
    final source = existingIndex == -1 ? draft : _localNotes[existingIndex];
    final verified = NotePasswordSecurity.verifyPassword(
      password: currentPassword,
      salt: source.passwordSalt,
      expectedHash: source.passwordHash,
    );
    if (!verified) {
      return (note: null, error: 'Current note password is incorrect.');
    }

    final updated = source.copyWith(
      clearPasswordProtection: true,
      updatedAt: DateTime.now(),
      syncStatus: NoteSyncStatus.pending,
    );
    setState(() {
      _localUnlockedNoteIds.remove(updated.id);
      if (existingIndex != -1) {
        _localNotes[existingIndex] = updated;
      }
      if (_activeEditorNote?.id == updated.id) {
        _activeEditorNote = updated;
      }
    });
    await _persistLocalNotes();
    return (note: updated, error: null);
  }

  void _lockNoteSession(String noteId) {
    widget.onLockNoteSession?.call(noteId);
    setState(() {
      _localUnlockedNoteIds.remove(noteId);
      if (_activeEditorNote?.id == noteId) {
        _activeEditorNote = null;
        _isCreatingNew = false;
      }
    });
  }

  Future<({Note? note, String? error})> _handleShareNote(
    Note draft,
    String recipientEmail,
    NoteSharePermission permission,
  ) async {
    if (widget.onShareNote != null) {
      final res = await widget.onShareNote!(
        draft.id,
        recipientEmail,
        permission,
      );
      if (res.note != null && mounted && _activeEditorNote?.id == draft.id) {
        setState(() => _activeEditorNote = res.note);
      }
      return res;
    }

    final normalized = recipientEmail.trim().toLowerCase();
    if (normalized.isEmpty || !normalized.contains('@')) {
      return (note: null, error: 'Enter a valid recipient email address.');
    }
    final existingIndex = _localNotes.indexWhere((item) => item.id == draft.id);
    final source = existingIndex == -1 ? draft : _localNotes[existingIndex];
    if (source.shares.any((s) => s.normalizedRecipientEmail == normalized)) {
      return (
        note: null,
        error: 'This note is already shared with that email address.',
      );
    }
    final newEntry = NoteShareEntry(
      recipientEmail: normalized,
      permission: permission,
      sharedAt: DateTime.now(),
      sharedByEmail: widget.user?.email ?? 'owner@noteflow.app',
      sharedByUid: widget.user?.uid,
    );
    final updated = source.copyWith(
      shares: List<NoteShareEntry>.unmodifiable([...source.shares, newEntry]),
      updatedAt: DateTime.now(),
    );
    setState(() {
      if (existingIndex == -1) {
        _localNotes.add(updated);
      } else {
        _localNotes[existingIndex] = updated;
      }
      if (_activeEditorNote?.id == updated.id) {
        _activeEditorNote = updated;
      }
    });
    await _persistLocalNotes();
    return (note: updated, error: null);
  }

  Future<({Note? note, String? error})> _handleUpdateSharePermission(
    Note draft,
    String recipientEmail,
    NoteSharePermission permission,
  ) async {
    if (widget.onUpdateSharePermission != null) {
      final res = await widget.onUpdateSharePermission!(
        draft.id,
        recipientEmail,
        permission,
      );
      if (res.note != null && mounted && _activeEditorNote?.id == draft.id) {
        setState(() => _activeEditorNote = res.note);
      }
      return res;
    }

    final normalized = recipientEmail.trim().toLowerCase();
    final existingIndex = _localNotes.indexWhere((item) => item.id == draft.id);
    final source = existingIndex == -1 ? draft : _localNotes[existingIndex];
    final updatedShares = source.shares.map((s) {
      if (s.normalizedRecipientEmail == normalized) {
        return s.copyWith(permission: permission);
      }
      return s;
    }).toList();
    final updated = source.copyWith(
      shares: List<NoteShareEntry>.unmodifiable(updatedShares),
      updatedAt: DateTime.now(),
    );
    setState(() {
      if (existingIndex != -1) {
        _localNotes[existingIndex] = updated;
      }
      if (_activeEditorNote?.id == updated.id) {
        _activeEditorNote = updated;
      }
    });
    await _persistLocalNotes();
    return (note: updated, error: null);
  }

  Future<({Note? note, String? error})> _handleRevokeShare(
    Note draft,
    String recipientEmail,
  ) async {
    if (widget.onRevokeShare != null) {
      final res = await widget.onRevokeShare!(draft.id, recipientEmail);
      if (res.note != null && mounted && _activeEditorNote?.id == draft.id) {
        setState(() => _activeEditorNote = res.note);
      }
      return res;
    }

    final normalized = recipientEmail.trim().toLowerCase();
    final existingIndex = _localNotes.indexWhere((item) => item.id == draft.id);
    final source = existingIndex == -1 ? draft : _localNotes[existingIndex];
    final remaining = source.shares
        .where((s) => s.normalizedRecipientEmail != normalized)
        .toList();
    final updated = source.copyWith(
      shares: List<NoteShareEntry>.unmodifiable(remaining),
      updatedAt: DateTime.now(),
    );
    setState(() {
      if (existingIndex != -1) {
        _localNotes[existingIndex] = updated;
      }
      if (_activeEditorNote?.id == updated.id) {
        _activeEditorNote = updated;
      }
    });
    await _persistLocalNotes();
    return (note: updated, error: null);
  }

  Future<void> _togglePin(Note note) async {
    if (widget.onTogglePin != null) {
      await widget.onTogglePin!(note.id);
      return;
    }

    final index = _localNotes.indexWhere((item) => item.id == note.id);
    if (index == -1) return;

    final pinning = !note.isPinned;
    final now = DateTime.now();
    setState(() {
      _localNotes[index] = note.copyWith(
        isPinned: pinning,
        pinnedAt: pinning ? now : null,
        clearPinnedAt: !pinning,
        updatedAt: now,
      );
    });
    await _persistLocalNotes();
  }

  Future<String?> _handleAddLabel(String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return 'Enter a label name.';
    if (widget.onAddLabel != null) {
      return widget.onAddLabel!(trimmed);
    }
    if (_labels.any((item) => item.toLowerCase() == trimmed.toLowerCase())) {
      return 'Label already exists.';
    }
    setState(() => _localLabelCatalog.add(trimmed));
    return null;
  }

  Future<String?> _handleRenameLabel(String oldName, String newName) async {
    final trimmedNew = newName.trim();
    if (trimmedNew.isEmpty) return 'Enter a label name.';
    if (widget.onRenameLabel != null) {
      final error = await widget.onRenameLabel!(oldName, trimmedNew);
      if (error == null && mounted && _selectedLabel == oldName) {
        setState(() => _selectedLabel = trimmedNew);
      }
      return error;
    }
    if (_labels.any(
      (item) =>
          item != oldName && item.toLowerCase() == trimmedNew.toLowerCase(),
    )) {
      return 'Label already exists.';
    }
    setState(() {
      _localLabelCatalog
        ..remove(oldName)
        ..add(trimmedNew);
      for (var i = 0; i < _localNotes.length; i++) {
        final note = _localNotes[i];
        if (!note.labels.contains(oldName)) continue;
        final updated = <String>[];
        for (final label in note.labels) {
          final next = label == oldName ? trimmedNew : label;
          if (!updated.contains(next)) updated.add(next);
        }
        _localNotes[i] = note.copyWith(
          labels: List<String>.unmodifiable(updated),
        );
      }
      if (_selectedLabel == oldName) {
        _selectedLabel = trimmedNew;
      }
    });
    await _persistLocalNotes();
    return null;
  }

  Future<String?> _handleDeleteLabel(String name) async {
    if (widget.onDeleteLabel != null) {
      final error = await widget.onDeleteLabel!(name);
      if (error == null && mounted && _selectedLabel == name) {
        setState(() => _selectedLabel = null);
      }
      return error;
    }
    setState(() {
      _localLabelCatalog.remove(name);
      for (var i = 0; i < _localNotes.length; i++) {
        final note = _localNotes[i];
        if (!note.labels.contains(name)) continue;
        _localNotes[i] = note.copyWith(
          labels: List<String>.unmodifiable(
            note.labels.where((item) => item != name),
          ),
        );
      }
      if (_selectedLabel == name) {
        _selectedLabel = null;
      }
    });
    await _persistLocalNotes();
    return null;
  }

  bool _isLightThemeActive(BuildContext context) {
    final mode = widget.themeMode;
    if (mode == PreferenceThemeMode.light) return true;
    if (mode == PreferenceThemeMode.dark) return false;
    return Theme.of(context).brightness == Brightness.light;
  }

  final MenuController _sidebarSettingsMenu = MenuController();
  final MenuController _headerSettingsMenu = MenuController();

  bool get _hasQuickSettings =>
      widget.onPreferences != null || widget.onThemeModeChanged != null;

  void _changeLayout(_NotesLayout layout) {
    if (widget.onViewModeChanged != null) {
      widget.onViewModeChanged!(
        layout == _NotesLayout.grid ? NotesViewMode.grid : NotesViewMode.list,
      );
    } else {
      setState(() => _localLayout = layout);
    }
  }

  /// Settings popover anchored to the gear button (theme switch, view mode,
  /// note text size) so users never leave the notes screen for quick tweaks.
  Widget _buildQuickSettingsButton(
    BuildContext context, {
    required MenuController controller,
    double iconSize = 20,
    Color? iconColor,
  }) {
    final layoutEnabled =
        widget.viewModeEnabled &&
        (widget.viewMode == null || widget.onViewModeChanged != null);
    return MenuAnchor(
      controller: controller,
      alignmentOffset: const Offset(0, 8),
      style: MenuStyle(
        padding: const WidgetStatePropertyAll(EdgeInsets.zero),
        elevation: const WidgetStatePropertyAll(10),
        backgroundColor: WidgetStatePropertyAll(context.colors.surface),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(22),
            side: BorderSide(color: context.tokens.glassBorder),
          ),
        ),
      ),
      menuChildren: [
        _QuickSettingsPanel(
          isDark: !_isLightThemeActive(context),
          onDarkChanged: widget.onThemeModeChanged == null
              ? null
              : (dark) => widget.onThemeModeChanged!(
                  dark ? PreferenceThemeMode.dark : PreferenceThemeMode.light,
                ),
          layout: _layout,
          onLayoutChanged: layoutEnabled ? _changeLayout : null,
          fontScale: widget.noteFontScale,
          onFontScaleChanged: widget.onNoteFontScaleChanged,
          onOpenAllSettings: widget.onPreferences == null
              ? null
              : () {
                  controller.close();
                  widget.onPreferences!();
                },
        ),
      ],
      builder: (context, menu, child) => IconButton(
        key: const Key('open-quick-settings'),
        tooltip: 'Settings',
        visualDensity: VisualDensity.compact,
        onPressed: widget.authBusy
            ? null
            : () => menu.isOpen ? menu.close() : menu.open(),
        icon: Icon(Icons.settings_outlined, size: iconSize, color: iconColor),
      ),
    );
  }

  void _openManageLabelsDialog() {
    showDialog<void>(
      context: context,
      builder: (_) => LabelManagementDialog(
        initialLabels: _labels,
        onAddLabel: _handleAddLabel,
        onRenameLabel: _handleRenameLabel,
        onDeleteLabel: _handleDeleteLabel,
      ),
    );
  }

  void _openAccountSettingsDialog() {
    showDialog<void>(
      context: context,
      builder: (_) => AccountSettingsDialog(
        user: widget.user,
        avatarBytes: widget.avatarBytes,
        onPickAvatar: widget.onPickAvatar,
        onRemoveAvatar: widget.onRemoveAvatar,
        authBusy: widget.authBusy,
        onLogout: widget.onLogout,
      ),
    );
  }

  void _openAiQaDialog({required bool isWide}) {
    final combined = <Note>[..._allNotes, ..._sharedWithMeNotes];
    showNoteAiQaDialog(
      context,
      candidateNotes: combined,
      viewerUid: widget.user?.uid,
      viewerEmail: widget.user?.email,
      isNoteUnlocked: _isNoteUnlocked,
      onOpenSourceNote: (sourceNote) {
        _openEditor(note: sourceNote, isWide: isWide);
      },
    );
  }

  int get _unsyncedCount =>
      _allNotes.where((n) => n.syncStatus != NoteSyncStatus.synced).length;

  Future<void> _handleSyncNow() async {
    if (_syncing) return;
    setState(() {
      _syncing = true;
      _syncFeedback = null;
    });
    if (widget.onSynchronizeNotes != null) {
      final error = await widget.onSynchronizeNotes!(
        simulateOfflineFailure: _offlineMode,
      );
      if (!mounted) return;
      setState(() {
        _syncing = false;
        _syncFeedback = error;
      });
      return;
    }

    // Standalone local mode fallback (R31).
    setState(() {
      _syncing = false;
      if (_offlineMode) {
        for (var i = 0; i < _localNotes.length; i++) {
          final current = _localNotes[i];
          if (current.syncStatus != NoteSyncStatus.synced) {
            _localNotes[i] = current.copyWith(
              syncStatus: NoteSyncStatus.failed,
            );
          }
        }
        _syncFeedback = 'Offline mode active: changes are saved locally and queued for sync.';
      } else {
        for (var i = 0; i < _localNotes.length; i++) {
          final current = _localNotes[i];
          if (current.syncStatus != NoteSyncStatus.synced) {
            _localNotes[i] = current.copyWith(
              syncStatus: NoteSyncStatus.synced,
            );
          }
        }
        _syncFeedback = null;
      }
    });
    await _persistLocalNotes();
  }

  Future<void> _openEditor({Note? note, required bool isWide}) async {
    if (note != null && note.isPasswordProtected && !_isNoteUnlocked(note)) {
      final unlocked = await _ensureNoteUnlocked(note);
      if (!unlocked || !mounted) return;
    }

    if (isWide) {
      setState(() {
        _editorSessionCounter++;
        _editorSessionKey =
            'editor-session-$_editorSessionCounter-${note?.id ?? 'new'}';
        _activeEditorNote = note;
        _isCreatingNew = note == null;
      });
      return;
    }

    final sharedSheet = note != null && _viewerShareEntry(note) != null
        ? ValueNotifier<Note?>(note)
        : null;
    _sharedSheetNote = sharedSheet;
    Widget editor(BuildContext sheetContext, Note? openedNote) {
      return NoteEditorPanel(
        initialNote: openedNote,
        noteFontScale: widget.noteFontScale,
        availableLabels: _labels,
        debounceDuration: widget.editorDebounceDuration,
        readOnly: _isReadOnlyForViewer(openedNote),
        sharedByEmail: openedNote == null
            ? null
            : _viewerShareEntry(openedNote)?.sharedByEmail,
        sharedAt: openedNote == null
            ? null
            : _viewerShareEntry(openedNote)?.sharedAt,
        onSave: _saveNote,
        onDelete: (target) => _deleteNoteWithoutConfirm(target.id),
        onEnablePassword: _handleEnableNotePassword,
        onChangePassword: _handleChangeNotePassword,
        onDisablePassword: _handleDisableNotePassword,
        onLockSession: openedNote == null
            ? null
            : () => _lockNoteSession(openedNote.id),
        onShareNote: _handleShareNote,
        onUpdateSharePermission: _handleUpdateSharePermission,
        onRevokeShare: _handleRevokeShare,
        onClose: () => Navigator.of(sheetContext).pop(),
      );
    }

    try {
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        backgroundColor: Colors.transparent,
        builder: (sheetContext) {
          return Padding(
            padding: EdgeInsets.only(
              bottom: MediaQuery.viewInsetsOf(sheetContext).bottom,
            ),
            child: SingleChildScrollView(
              child: sharedSheet == null
                  ? editor(sheetContext, note)
                  : ValueListenableBuilder<Note?>(
                      valueListenable: sharedSheet,
                      builder: (context, latest, _) {
                        if (latest != null) return editor(sheetContext, latest);
                        return AlertDialog(
                          title: const Text('Shared note unavailable'),
                          content: const Text(
                            'Sharing access ended or you are offline.',
                          ),
                          actions: [
                            TextButton(
                              onPressed: () => Navigator.of(sheetContext).pop(),
                              child: const Text('Close'),
                            ),
                          ],
                        );
                      },
                    ),
            ),
          );
        },
      );
    } finally {
      if (identical(_sharedSheetNote, sharedSheet)) _sharedSheetNote = null;
      sharedSheet?.dispose();
    }
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final isWide = constraints.maxWidth >= AppBreakpoints.expanded;
        final isCompact = constraints.maxWidth < AppBreakpoints.medium;
        final notes = _visibleNotes;
        final showSideEditor =
            isWide && (_isCreatingNew || _activeEditorNote != null);

        return Scaffold(
          body: AppBackground(
            child: SafeArea(
              bottom: !isCompact,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (isWide)
                    RepaintBoundary(
                      child: _buildSidebar(context, isWide: isWide),
                    ),
                  Expanded(
                    flex: 7,
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 1320),
                        child: _buildMainContent(
                          context,
                          notes: notes,
                          isCompact: isCompact,
                          isWide: isWide,
                        ),
                      ),
                    ),
                  ),
                  AnimatedSwitcher(
                    duration: const Duration(milliseconds: 220),
                    reverseDuration: const Duration(milliseconds: 180),
                    switchInCurve: Curves.easeOutCubic,
                    switchOutCurve: Curves.easeInCubic,
                    transitionBuilder: (child, animation) {
                      final slide = Tween<Offset>(
                        begin: const Offset(0.06, 0),
                        end: Offset.zero,
                      ).animate(animation);
                      return FadeTransition(
                        opacity: animation,
                        child: SlideTransition(position: slide, child: child),
                      );
                    },
                    child: showSideEditor
                        ? ConstrainedBox(
                            key: ValueKey('side-editor-$_editorSessionKey'),
                            constraints: const BoxConstraints(
                              minWidth: AppSizes.editorPanelMinWidth,
                              maxWidth: 440,
                            ),
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(
                                0,
                                AppSpacing.lg,
                                AppSpacing.lg,
                                AppSpacing.lg,
                              ),
                              child: SingleChildScrollView(
                                child: NoteEditorPanel(
                                  key: ValueKey(_editorSessionKey),
                                  initialNote: _activeEditorNote,
                                  noteFontScale: widget.noteFontScale,
                                  availableLabels: _labels,
                                  embedded: true,
                                  debounceDuration:
                                      widget.editorDebounceDuration,
                                  readOnly: _isReadOnlyForViewer(
                                    _activeEditorNote,
                                  ),
                                  sharedByEmail: _activeEditorNote == null
                                      ? null
                                      : _viewerShareEntry(_activeEditorNote!)
                                            ?.sharedByEmail,
                                  sharedAt: _activeEditorNote == null
                                      ? null
                                      : _viewerShareEntry(_activeEditorNote!)
                                            ?.sharedAt,
                                  onSave: _saveNote,
                                  onDelete: (target) =>
                                      _deleteNoteWithoutConfirm(target.id),
                                  onEnablePassword: _handleEnableNotePassword,
                                  onChangePassword: _handleChangeNotePassword,
                                  onDisablePassword: _handleDisableNotePassword,
                                  onLockSession: _activeEditorNote == null
                                      ? null
                                      : () => _lockNoteSession(
                                          _activeEditorNote!.id,
                                        ),
                                  onShareNote: _handleShareNote,
                                  onUpdateSharePermission:
                                      _handleUpdateSharePermission,
                                  onRevokeShare: _handleRevokeShare,
                                  onClose: () => setState(() {
                                    _activeEditorNote = null;
                                    _isCreatingNew = false;
                                  }),
                                ),
                              ),
                            ),
                          )
                        : const SizedBox.shrink(
                            key: ValueKey('no-side-editor'),
                          ),
                  ),
                ],
              ),
            ),
          ),
          floatingActionButton: showSideEditor
              ? null
              : FloatingActionButton.extended(
                  key: const Key('create-note-button'),
                  onPressed: () => _openEditor(isWide: isWide),
                  backgroundColor: AppColors.charcoal,
                  foregroundColor: Colors.white,
                  icon: const Icon(Icons.add_rounded),
                  label: const Text('New note'),
                ),
          bottomNavigationBar: isWide
              ? null
              : NavigationBar(
                  selectedIndex: switch (_section) {
                    _NotesSection.all => 0,
                    _NotesSection.pinned => 1,
                    _NotesSection.shared => 2,
                  },
                  onDestinationSelected: (index) {
                    setState(() {
                      _section = switch (index) {
                        0 => _NotesSection.all,
                        1 => _NotesSection.pinned,
                        _ => _NotesSection.shared,
                      };
                      _selectedLabel = null;
                    });
                  },
                  destinations: const [
                    NavigationDestination(
                      icon: Icon(Icons.notes_outlined),
                      selectedIcon: Icon(Icons.notes_rounded),
                      label: 'All notes',
                    ),
                    NavigationDestination(
                      icon: Icon(Icons.push_pin_outlined),
                      selectedIcon: Icon(Icons.push_pin_rounded),
                      label: 'Pinned',
                    ),
                    NavigationDestination(
                      icon: Icon(Icons.people_alt_outlined),
                      selectedIcon: Icon(Icons.people_alt_rounded),
                      label: 'Shared with me',
                    ),
                  ],
                ),
        );
      },
    );
  }

  Widget _buildSidebar(BuildContext context, {required bool isWide}) {
    final tokens = context.tokens;
    final colors = context.colors;
    final text = context.text;

    return Container(
      width: AppSizes.sidebarWidth,
      decoration: BoxDecoration(
        color: tokens.glassFill,
        border: Border(right: BorderSide(color: tokens.glassBorder)),
      ),
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.xl,
        AppSpacing.lg,
        AppSpacing.lg,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Padding(
            padding: EdgeInsets.only(left: AppSpacing.xs),
            child: Align(
              alignment: Alignment.centerLeft,
              child: BrandBadge(size: 36),
            ),
          ),
          const SizedBox(height: AppSpacing.xl),
          // MINO-style "Add new" button with solid dark icon badge + 3 color dots
          GradientButton(
            key: const Key('sidebar-create-note'),
            label: 'New note',
            icon: Icons.add_rounded,
            height: 44,
            onPressed: () => _openEditor(isWide: isWide),
          ),
          const SizedBox(height: AppSpacing.md),
          Padding(
            padding: const EdgeInsets.only(left: AppSpacing.md),
            child: Row(
              children: [
                for (final dot in const [
                  Color(0xFFD4EDC9),
                  Color(0xFFCCCBE6),
                  AppColors.brandRed,
                ])
                  Container(
                    width: 11,
                    height: 11,
                    margin: const EdgeInsets.only(right: 8),
                    decoration: BoxDecoration(
                      color: dot,
                      shape: BoxShape.circle,
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.lg),
          _SidebarItem(
            icon: Icons.calendar_today_outlined,
            label: 'All notes',
            selected: _section == _NotesSection.all && _selectedLabel == null,
            onTap: () => setState(() {
              _section = _NotesSection.all;
              _selectedLabel = null;
            }),
          ),
          const SizedBox(height: AppSpacing.xs),
          _SidebarItem(
            icon: Icons.push_pin_outlined,
            label: 'Pinned',
            selected: _section == _NotesSection.pinned,
            onTap: () => setState(() {
              _section = _NotesSection.pinned;
              _selectedLabel = null;
            }),
          ),
          const SizedBox(height: AppSpacing.xs),
          _SidebarItem(
            key: const Key('nav-shared-with-me'),
            icon: Icons.people_alt_outlined,
            label: 'Shared with me',
            selected: _section == _NotesSection.shared,
            onTap: () => setState(() {
              _section = _NotesSection.shared;
              _selectedLabel = null;
            }),
          ),
          const SizedBox(height: AppSpacing.xl),
          Padding(
            padding: const EdgeInsets.only(
              left: AppSpacing.md,
              bottom: AppSpacing.xs,
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'FOLDERS & LABELS',
                    style: text.labelSmall?.copyWith(
                      color: tokens.textMuted,
                      letterSpacing: 1.0,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                IconButton(
                  key: const Key('sidebar-manage-labels'),
                  tooltip: 'Manage labels',
                  onPressed: _openManageLabelsDialog,
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.create_new_folder_outlined, size: 18),
                ),
              ],
            ),
          ),
          Expanded(
            child: ListView(
              padding: EdgeInsets.zero,
              children: [
                for (var i = 0; i < _labels.length; i++)
                  Padding(
                    padding: const EdgeInsets.only(bottom: AppSpacing.xxs),
                    child: _SidebarItem(
                      icon: Icons.folder_outlined,
                      dotColor: tokens.noteAccent(i),
                      label: _labels[i],
                      selected: _selectedLabel == _labels[i],
                      onTap: () => setState(() {
                        _section = _NotesSection.all;
                        _selectedLabel = _selectedLabel == _labels[i]
                            ? null
                            : _labels[i];
                      }),
                    ),
                  ),
              ],
            ),
          ),
          Divider(color: colors.outlineVariant),
          const SizedBox(height: AppSpacing.xs),
          Material(
            color: Colors.transparent,
            borderRadius: AppRadius.mdAll,
            child: InkWell(
              key: const Key('sidebar-profile-card'),
              onTap: _openAccountSettingsDialog,
              borderRadius: AppRadius.mdAll,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.xs,
                  vertical: AppSpacing.xs,
                ),
                child: Row(
                  children: [
                    CircleAvatar(
                      radius: 18,
                      backgroundColor: colors.primaryContainer,
                      backgroundImage: widget.avatarBytes != null
                          ? MemoryImage(widget.avatarBytes!)
                          : null,
                      child: widget.avatarBytes == null
                          ? Icon(
                              Icons.person_outline_rounded,
                              color: colors.onPrimaryContainer,
                              size: 18,
                            )
                          : null,
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            widget.user?.displayName ??
                                widget.user?.email ??
                                'Personal space',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: text.labelMedium?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          Text(
                            widget.user?.email ?? 'Your notes',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: text.bodySmall?.copyWith(
                              color: tokens.textMuted,
                            ),
                          ),
                          if (widget.user != null)
                            Text(
                              'Firebase UID: ${widget.user!.uid}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: text.labelSmall?.copyWith(
                                color: tokens.textMuted,
                                fontSize: 10,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
          Container(
            key: const Key('sidebar-account-actions'),
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
            decoration: BoxDecoration(
              color: colors.surfaceContainerHighest.withValues(alpha: 0.45),
              borderRadius: AppRadius.pillAll,
              border: Border.all(color: tokens.glassBorder),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                if (widget.onProfile != null)
                  IconButton(
                    key: const Key('open-profile'),
                    tooltip: 'Profile',
                    visualDensity: VisualDensity.compact,
                    onPressed: widget.authBusy ? null : widget.onProfile,
                    icon: Icon(
                      Icons.person_outline_rounded,
                      size: 19,
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                if (_hasQuickSettings)
                  _buildQuickSettingsButton(
                    context,
                    controller: _sidebarSettingsMenu,
                    iconSize: 19,
                    iconColor: colors.onSurfaceVariant,
                  ),
                if (widget.onChangePassword != null)
                  IconButton(
                    key: const Key('open-change-password'),
                    tooltip: 'Change password',
                    visualDensity: VisualDensity.compact,
                    onPressed: widget.authBusy ? null : widget.onChangePassword,
                    icon: Icon(
                      Icons.lock_reset_rounded,
                      size: 19,
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                if (widget.onLogout != null)
                  IconButton(
                    key: const Key('logout'),
                    tooltip: 'Đăng xuất',
                    visualDensity: VisualDensity.compact,
                    onPressed: widget.authBusy ? null : widget.onLogout,
                    icon: Icon(
                      Icons.logout_rounded,
                      size: 19,
                      color: colors.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMainContent(
    BuildContext context, {
    required List<Note> notes,
    required bool isCompact,
    required bool isWide,
  }) {
    final text = context.text;
    final tokens = context.tokens;
    final title =
        _selectedLabel ??
        switch (_section) {
          _NotesSection.all => 'MY NOTES',
          _NotesSection.pinned => 'Pinned notes',
          _NotesSection.shared => 'Shared with me',
        };
    final subtitle = _selectedLabel != null
        ? 'Filtered notes in $_selectedLabel.'
        : switch (_section) {
            _NotesSection.all =>
              'Organized folders and notes in one clean workspace.',
            _NotesSection.pinned =>
              'Your most important thoughts, close at hand.',
            _NotesSection.shared =>
              'Notes shared with your account, with real-time updates.',
          };

    return Column(
      children: [
        if (!isWide)
          _buildTopHeader(context, isWide: isWide, isCompact: isCompact),
        Expanded(
          child: ListView(
            padding: EdgeInsets.fromLTRB(
              isCompact ? AppSpacing.lg : AppSpacing.xxl,
              AppSpacing.lg,
              isCompact ? AppSpacing.lg : AppSpacing.xxl,
              96,
            ),
            children: [
              if (widget.user != null && !widget.user!.emailVerified) ...[
                widget.verificationBanner ?? _buildUnverifiedBanner(context),
                const SizedBox(height: AppSpacing.md),
              ],
              if (widget.authError != null) ...[
                Semantics(
                  liveRegion: true,
                  child: Text(
                    widget.authError!,
                    style: text.bodySmall?.copyWith(color: tokens.danger),
                  ),
                ),
                const SizedBox(height: AppSpacing.md),
              ],
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          style: text.headlineMedium?.copyWith(
                            fontSize: isCompact ? 24 : 28,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 0.3,
                          ),
                        ),
                        const SizedBox(height: AppSpacing.xxs),
                        Text(
                          subtitle,
                          style: text.bodyMedium?.copyWith(
                            color: tokens.textMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (!isCompact) ...[
                    const SizedBox(width: AppSpacing.lg),
                    _buildDateBadge(context),
                  ],
                ],
              ),
              const SizedBox(height: AppSpacing.lg),
              _buildSearchAndLayout(context, isWide: isWide),
              const SizedBox(height: AppSpacing.xl),
              // MINO-style "Recent Folders" pastel cards on desktop layout
              if (isWide && _labels.isNotEmpty) ...[
                _buildRecentFoldersSection(context),
                const SizedBox(height: AppSpacing.xl),
              ],
              _buildSectionHeading(context, notes.length),
              if (_syncFeedback != null) ...[
                const SizedBox(height: AppSpacing.xs),
                Semantics(
                  liveRegion: true,
                  child: Text(
                    _syncFeedback!,
                    key: const Key('notes-sync-feedback'),
                    style: text.bodySmall?.copyWith(color: tokens.warning),
                  ),
                ),
              ],
              const SizedBox(height: AppSpacing.md),
              _buildLabelFilters(context),
              const SizedBox(height: AppSpacing.lg),
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 180),
                switchInCurve: Curves.easeOutCubic,
                switchOutCurve: Curves.easeInCubic,
                transitionBuilder: (child, animation) =>
                    FadeTransition(opacity: animation, child: child),
                child: KeyedSubtree(
                  key: ValueKey(
                    'notes-view-${_section.name}-${_selectedLabel ?? 'all'}-${_layout.name}-${widget.isLoading}-${widget.errorMessage != null}-${notes.isEmpty}',
                  ),
                  child: widget.isLoading
                      ? const LoadingStateView(message: 'Loading your notes...')
                      : widget.errorMessage != null
                      ? ErrorStateView(
                          message: widget.errorMessage!,
                          onRetry: widget.onRetry,
                        )
                      : notes.isEmpty
                      ? _buildEmptyState(isWide: isWide)
                      : _layout == _NotesLayout.grid
                      ? _buildGrid(notes, isCompact: isCompact, isWide: isWide)
                      : _buildList(notes, isWide: isWide),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildRecentFoldersSection(BuildContext context) {
    final text = context.text;
    final tokens = context.tokens;
    final folderLabels = _labels.take(3).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text(
              'Recent Folders',
              style: text.titleLarge?.copyWith(
                fontWeight: FontWeight.w700,
                fontSize: 19,
              ),
            ),
            const Spacer(),
            Text(
              '${_labels.length} folders',
              style: text.labelSmall?.copyWith(color: tokens.textMuted),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.md),
        SizedBox(
          height: 132,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < folderLabels.length; i++) ...[
                Expanded(
                  child: _FolderCard(
                    label: folderLabels[i],
                    colorIndex: i,
                    selected: _selectedLabel == folderLabels[i],
                    noteCount: _allNotes
                        .where((n) => n.labels.contains(folderLabels[i]))
                        .length,
                    onTap: () => setState(() {
                      _selectedLabel = _selectedLabel == folderLabels[i]
                          ? null
                          : folderLabels[i];
                    }),
                  ),
                ),
                const SizedBox(width: AppSpacing.md),
              ],
              SizedBox(
                width: 136,
                child: _NewFolderActionCard(onTap: _openManageLabelsDialog),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildTopHeader(
    BuildContext context, {
    required bool isWide,
    required bool isCompact,
  }) {
    final user = widget.user;
    final text = context.text;
    final tokens = context.tokens;

    if (!isWide && user == null) {
      return Container(
        decoration: BoxDecoration(
          color: tokens.glassFill,
          border: Border(bottom: BorderSide(color: tokens.glassBorder)),
        ),
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.lg,
          AppSpacing.md,
          AppSpacing.lg,
          AppSpacing.md,
        ),
        child: Row(
          children: [
            const BrandBadge(size: 32),
            const Spacer(),
            CircleAvatar(
              radius: 16,
              backgroundColor: context.colors.primaryContainer,
              child: Icon(
                Icons.person_outline_rounded,
                color: context.colors.onPrimaryContainer,
                size: 18,
              ),
            ),
          ],
        ),
      );
    }

    if (user == null) {
      return const SizedBox(height: AppSpacing.sm);
    }

    return Container(
      decoration: BoxDecoration(
        color: tokens.glassFill,
        border: Border(bottom: BorderSide(color: tokens.glassBorder)),
      ),
      padding: EdgeInsets.fromLTRB(
        isCompact ? AppSpacing.lg : AppSpacing.xxl,
        AppSpacing.md,
        isCompact ? AppSpacing.lg : AppSpacing.xxl,
        AppSpacing.md,
      ),
      child: Wrap(
        spacing: AppSpacing.md,
        runSpacing: AppSpacing.xs,
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          InkWell(
            key: const Key('header-profile-card'),
            onTap: _openAccountSettingsDialog,
            borderRadius: AppRadius.smAll,
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.xs,
                vertical: 2,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (!isWide) ...[
                    const BrandBadge(size: 30, showText: false),
                    const SizedBox(width: AppSpacing.sm),
                  ],
                  Flexible(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          'Xin chào, ${user.displayName ?? user.email ?? 'bạn'}',
                          style: text.titleSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        SelectableText(
                          'Firebase UID: ${user.uid}',
                          style: text.bodySmall?.copyWith(
                            color: tokens.textMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (widget.onChangePassword != null)
            IconButton(
              key: const Key('open-change-password'),
              tooltip: 'Change password',
              onPressed: widget.authBusy ? null : widget.onChangePassword,
              icon: const Icon(Icons.lock_reset_rounded),
            ),
          if (widget.onProfile != null)
            IconButton(
              key: const Key('open-profile'),
              tooltip: 'Profile',
              onPressed: widget.authBusy ? null : widget.onProfile,
              icon: const Icon(Icons.person_outline_rounded),
            ),
          if (_hasQuickSettings)
            _buildQuickSettingsButton(context, controller: _headerSettingsMenu),
          if (widget.onLogout != null)
            OutlinedButton.icon(
              key: const Key('logout'),
              onPressed: widget.authBusy ? null : widget.onLogout,
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(0, 40),
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.md,
                  vertical: AppSpacing.xs,
                ),
              ),
              icon: const Icon(Icons.logout_rounded, size: 16),
              label: Text(widget.authBusy ? 'Đang xử lý…' : 'Đăng xuất'),
            ),
        ],
      ),
    );
  }

  Widget _buildUnverifiedBanner(BuildContext context) {
    final tokens = context.tokens;
    final text = context.text;

    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: tokens.warning.withValues(alpha: 0.12),
        borderRadius: AppRadius.mdAll,
        border: Border.all(color: tokens.warning.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: [
          Icon(Icons.mark_email_unread_outlined, color: tokens.warning),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Text(
              'Email chưa được xác minh. Vui lòng hoàn tất xác minh email. '
              'Bạn vẫn có thể sử dụng ứng dụng.',
              style: text.bodySmall?.copyWith(color: context.colors.onSurface),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDateBadge(BuildContext context) {
    final now = DateTime.now();
    final weekday = const [
      'Monday',
      'Tuesday',
      'Wednesday',
      'Thursday',
      'Friday',
      'Saturday',
      'Sunday',
    ][now.weekday - 1];
    final month = const [
      'January',
      'February',
      'March',
      'April',
      'May',
      'June',
      'July',
      'August',
      'September',
      'October',
      'November',
      'December',
    ][now.month - 1];

    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm,
      ),
      decoration: BoxDecoration(
        color: context.tokens.glassFill,
        border: Border.all(color: context.tokens.glassBorder),
        borderRadius: AppRadius.mdAll,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.calendar_month_outlined,
            size: 16,
            color: context.tokens.textMuted,
          ),
          const SizedBox(width: AppSpacing.xs),
          Text(
            '$weekday, ${now.day} $month',
            style: context.text.labelMedium?.copyWith(
              color: context.tokens.textMuted,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSearchAndLayout(BuildContext context, {required bool isWide}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: TextField(
                key: const Key('notes-search-input'),
                controller: _searchController,
                onChanged: (value) => setState(() => _query = value),
                decoration: InputDecoration(
                  hintText: 'Search your notes...',
                  prefixIcon: const Icon(Icons.search_rounded),
                  suffixIcon: _query.isEmpty
                      ? null
                      : IconButton(
                          tooltip: 'Clear search',
                          onPressed: () {
                            _searchController.clear();
                            setState(() => _query = '');
                          },
                          icon: const Icon(Icons.close_rounded),
                        ),
                ),
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            FilledButton.icon(
              key: const Key('open-ai-qa-button'),
              style: FilledButton.styleFrom(
                backgroundColor: AppColors.charcoal,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.md,
                  vertical: AppSpacing.sm + 2,
                ),
              ),
              onPressed: () => _openAiQaDialog(isWide: isWide),
              icon: const Icon(Icons.auto_awesome_rounded, size: 17),
              label: const Text('Ask AI'),
            ),
            const SizedBox(width: AppSpacing.sm),
            _LayoutToggle(
              layout: _layout,
              enabled:
                  widget.viewModeEnabled &&
                  (widget.viewMode == null || widget.onViewModeChanged != null),
              onChanged: (layout) {
                if (widget.onViewModeChanged != null) {
                  widget.onViewModeChanged!(
                    layout == _NotesLayout.grid
                        ? NotesViewMode.grid
                        : NotesViewMode.list,
                  );
                } else {
                  setState(() => _localLayout = layout);
                }
              },
            ),
          ],
        ),
        if (widget.preferencesError != null) ...[
          const SizedBox(height: AppSpacing.sm),
          Semantics(
            liveRegion: true,
            child: Text(
              widget.preferencesError!,
              style: TextStyle(color: context.colors.error),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildSectionHeading(BuildContext context, int count) {
    final text = context.text;
    final colors = context.colors;

    return Wrap(
      spacing: AppSpacing.sm,
      runSpacing: AppSpacing.xs,
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'My Notes',
              style: text.titleLarge?.copyWith(
                fontWeight: FontWeight.w700,
                fontSize: 19,
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
              decoration: BoxDecoration(
                color: colors.primaryContainer,
                borderRadius: AppRadius.pillAll,
              ),
              child: Text(
                '$count',
                style: text.labelSmall?.copyWith(
                  color: colors.onPrimaryContainer,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
        Wrap(
          spacing: AppSpacing.xs,
          runSpacing: AppSpacing.xs,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (_selectedLabel != null)
              TextButton.icon(
                onPressed: () => setState(() => _selectedLabel = null),
                icon: const Icon(Icons.close_rounded, size: 16),
                label: const Text('Clear filter'),
              ),
            FilterChip(
              key: const Key('toggle-offline-mode-button'),
              label: Text(_offlineMode ? 'Offline mode' : 'Online'),
              selected: _offlineMode,
              avatar: Icon(
                _offlineMode
                    ? Icons.cloud_off_rounded
                    : Icons.cloud_done_outlined,
                size: 16,
              ),
              onSelected: (value) {
                setState(() {
                  _offlineMode = value;
                  _syncFeedback = value
                      ? 'Offline mode active: edits save locally first.'
                      : null;
                });
                if (!value && _unsyncedCount > 0) {
                  unawaited(_handleSyncNow());
                }
              },
            ),
            if (_unsyncedCount > 0 || _offlineMode || _syncFeedback != null)
              TextButton.icon(
                key: const Key('sync-notes-now-button'),
                onPressed: _syncing ? null : _handleSyncNow,
                icon: Icon(
                  _syncing ? Icons.sync_rounded : Icons.cloud_sync_outlined,
                  size: 16,
                ),
                label: Text(
                  _unsyncedCount > 0
                      ? 'Sync now ($_unsyncedCount)'
                      : 'Sync now',
                ),
              ),
            TextButton.icon(
              key: const Key('manage-labels-button'),
              onPressed: _openManageLabelsDialog,
              icon: const Icon(Icons.folder_open_rounded, size: 16),
              label: const Text('Manage labels'),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildLabelFilters(BuildContext context) {
    if (_labels.isEmpty) return const SizedBox.shrink();
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          _LabelFilterChip(
            label: 'All',
            selected: _selectedLabel == null,
            onTap: () => setState(() => _selectedLabel = null),
          ),
          ..._labels.map(
            (label) => Padding(
              padding: const EdgeInsets.only(left: AppSpacing.sm),
              child: _LabelFilterChip(
                label: label,
                selected: _selectedLabel == label,
                onTap: () => setState(() {
                  _selectedLabel = _selectedLabel == label ? null : label;
                }),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildGrid(
    List<Note> notes, {
    required bool isCompact,
    required bool isWide,
  }) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = constraints.maxWidth >= 860
            ? 3
            : constraints.maxWidth >= 540
            ? 2
            : 1;

        return GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          itemCount: notes.length,
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            mainAxisSpacing: AppSpacing.lg,
            crossAxisSpacing: AppSpacing.lg,
            mainAxisExtent:
                (isCompact ? 236 : 254) +
                (widget.noteFontScale - 1).clamp(0.0, 0.5).toDouble() * 180,
          ),
          itemBuilder: (context, index) {
            final note = notes[index];
            return RepaintBoundary(
              child: _NoteCard(
                note: note,
                isUnlocked: _isNoteUnlocked(note),
                viewerShareEntry: _viewerShareEntry(note),
                fontScale: widget.noteFontScale,
                onTap: () => _openEditor(note: note, isWide: isWide),
                onTogglePin: () => _togglePin(note),
                onDelete: () => _confirmAndDelete(note),
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildList(List<Note> notes, {required bool isWide}) {
    return Column(
      children: [
        for (final note in notes) ...[
          RepaintBoundary(
            child: _NoteListTile(
              note: note,
              isUnlocked: _isNoteUnlocked(note),
              viewerShareEntry: _viewerShareEntry(note),
              fontScale: widget.noteFontScale,
              onTap: () => _openEditor(note: note, isWide: isWide),
              onTogglePin: () => _togglePin(note),
              onDelete: () => _confirmAndDelete(note),
            ),
          ),
          const SizedBox(height: AppSpacing.sm + 2),
        ],
      ],
    );
  }

  Widget _buildEmptyState({required bool isWide}) {
    final searching = _query.trim().isNotEmpty || _selectedLabel != null;
    if (searching) {
      return EmptyStateView(
        icon: Icons.search_off_rounded,
        title: 'No notes found',
        message: 'Try another search or clear your label filter.',
        actionLabel: 'Clear filter',
        onAction: () {
          _searchController.clear();
          setState(() {
            _query = '';
            _selectedLabel = null;
          });
        },
      );
    }

    if (_section == _NotesSection.pinned) {
      return const EmptyStateView(
        icon: Icons.push_pin_outlined,
        title: 'Nothing pinned yet',
        message: 'Pin a note to keep it close at hand.',
      );
    }

    if (_section == _NotesSection.shared) {
      return const EmptyStateView(
        icon: Icons.people_alt_outlined,
        title: 'No notes shared with you yet',
        message: 'When teammates share notes with your email address, they will appear here.',
      );
    }

    return EmptyStateView(
      icon: Icons.note_add_outlined,
      title: 'Your workspace is empty',
      message: 'Create your first note to capture ideas and thoughts.',
      actionLabel: 'Create note',
      onAction: () => _openEditor(isWide: isWide),
    );
  }
}

class _FolderCard extends StatelessWidget {
  const _FolderCard({
    required this.label,
    required this.colorIndex,
    required this.selected,
    required this.noteCount,
    required this.onTap,
  });

  final String label;
  final int colorIndex;
  final bool selected;
  final int noteCount;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final text = context.text;
    final fill =
        AppColors.folderPastels[colorIndex % AppColors.folderPastels.length];
    final iconColor = AppColors
        .folderIconColors[colorIndex % AppColors.folderIconColors.length];

    return Material(
      color: fill,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(
          color: selected ? AppColors.charcoal : Colors.transparent,
          width: selected ? 1.6 : 1,
        ),
      ),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(18),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 16, 16, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: iconColor,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: const Icon(
                      Icons.insert_drive_file_rounded,
                      color: Colors.white,
                      size: 19,
                    ),
                  ),
                  const Spacer(),
                  Icon(
                    Icons.more_horiz_rounded,
                    color: AppColors.charcoal.withValues(alpha: 0.65),
                    size: 20,
                  ),
                ],
              ),
              const Spacer(),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: text.titleMedium?.copyWith(
                  color: AppColors.charcoal,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                '$noteCount ${noteCount == 1 ? 'note' : 'notes'}',
                style: text.labelSmall?.copyWith(
                  color: AppColors.charcoal.withValues(alpha: 0.55),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _NewFolderActionCard extends StatelessWidget {
  const _NewFolderActionCard({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final text = context.text;
    final tokens = context.tokens;

    return Material(
      color: tokens.glassFill,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: context.colors.outline, width: 1.2),
      ),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(18),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: 30,
              height: 30,
              decoration: BoxDecoration(
                color: AppColors.charcoal,
                borderRadius: BorderRadius.circular(8),
              ),
              child: const Icon(
                Icons.create_new_folder_rounded,
                color: Colors.white,
                size: 16,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'New folder',
              style: text.labelMedium?.copyWith(
                fontWeight: FontWeight.w700,
                color: context.colors.onSurface,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SidebarItem extends StatelessWidget {
  const _SidebarItem({
    super.key,
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
    this.dotColor,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final Color? dotColor;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final text = context.text;
    final tokens = context.tokens;

    return Material(
      color: selected
          ? colors.primaryContainer.withValues(alpha: 0.85)
          : Colors.transparent,
      borderRadius: AppRadius.mdAll,
      child: InkWell(
        onTap: onTap,
        borderRadius: AppRadius.mdAll,
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.md,
            vertical: AppSpacing.sm + 3,
          ),
          child: Row(
            children: [
              if (dotColor != null)
                Container(
                  width: 10,
                  height: 10,
                  margin: const EdgeInsets.symmetric(horizontal: 4),
                  decoration: BoxDecoration(
                    color: dotColor,
                    shape: BoxShape.circle,
                  ),
                )
              else
                Icon(
                  icon,
                  size: 19,
                  color: selected ? colors.primary : tokens.textMuted,
                ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: text.labelLarge?.copyWith(
                    color: selected
                        ? colors.onPrimaryContainer
                        : colors.onSurfaceVariant,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _LayoutToggle extends StatelessWidget {
  const _LayoutToggle({
    required this.layout,
    required this.onChanged,
    this.enabled = true,
  });

  final _NotesLayout layout;
  final ValueChanged<_NotesLayout> onChanged;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;

    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: tokens.glassFill,
        border: Border.all(color: tokens.glassBorder),
        borderRadius: AppRadius.mdAll,
      ),
      child: Row(
        children: [
          _LayoutButton(
            icon: Icons.grid_view_rounded,
            label: 'Grid view',
            selected: layout == _NotesLayout.grid,
            onTap: enabled ? () => onChanged(_NotesLayout.grid) : null,
          ),
          _LayoutButton(
            icon: Icons.view_agenda_outlined,
            label: 'List view',
            selected: layout == _NotesLayout.list,
            onTap: enabled ? () => onChanged(_NotesLayout.list) : null,
          ),
        ],
      ),
    );
  }
}

class _LayoutButton extends StatelessWidget {
  const _LayoutButton({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final tokens = context.tokens;

    return IconButton(
      tooltip: label,
      onPressed: onTap,
      visualDensity: VisualDensity.compact,
      style: IconButton.styleFrom(
        backgroundColor: selected
            ? colors.primaryContainer
            : Colors.transparent,
        foregroundColor: selected
            ? colors.onPrimaryContainer
            : tokens.textMuted,
        shape: RoundedRectangleBorder(borderRadius: AppRadius.smAll),
      ),
      icon: Icon(icon, size: 19),
    );
  }
}

class _LabelFilterChip extends StatelessWidget {
  const _LabelFilterChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;

    return FilterChip(
      key: Key('filter-label-chip-$label'),
      label: Text(label),
      selected: selected,
      onSelected: (_) => onTap(),
      showCheckmark: false,
      backgroundColor: context.tokens.glassFill,
      selectedColor: colors.primaryContainer,
      side: BorderSide(
        color: selected ? colors.primary : context.tokens.glassBorder,
      ),
      labelStyle: context.text.labelMedium?.copyWith(
        color: selected ? colors.onPrimaryContainer : colors.onSurfaceVariant,
        fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
      ),
      shape: RoundedRectangleBorder(borderRadius: AppRadius.smAll),
    );
  }
}

/// MINO-inspired solid pastel Note Card:
/// - Solid pastel fill (`#EBE886` yellow, `#F1ACAC` coral, `#77BFE6` sky blue, etc.)
/// - Top date + pin/more menu
/// - Bold title + dark rounded-square edit icon badge (`#111827`)
/// - Multi-line body text
/// - Bottom clock icon + timestamp and label badges
class _NoteCard extends StatelessWidget {
  const _NoteCard({
    required this.note,
    required this.isUnlocked,
    this.fontScale = 1,
    required this.onTap,
    required this.onTogglePin,
    required this.onDelete,
    this.viewerShareEntry,
  });

  final Note note;
  final bool isUnlocked;
  final NoteShareEntry? viewerShareEntry;
  final double fontScale;
  final VoidCallback onTap;
  final VoidCallback onTogglePin;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final text = context.text;
    final cardFill = tokens.noteCardFill(note.colorIndex);
    const inkColor = AppColors.charcoal;
    final subInkColor = AppColors.charcoal.withValues(alpha: 0.68);
    final isLockedContent = note.isPasswordProtected && !isUnlocked;
    final isSharedNote = note.isShared || viewerShareEntry != null;

    return Material(
      color: cardFill,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(
          color: note.isPinned
              ? inkColor.withValues(alpha: 0.45)
              : inkColor.withValues(alpha: 0.06),
          width: note.isPinned ? 1.5 : 1,
        ),
      ),
      child: InkWell(
        key: Key('note-card-${note.id}'),
        onTap: onTap,
        borderRadius: BorderRadius.circular(20),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 18, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      _formatShortDate(note.updatedAt),
                      style: text.labelSmall?.copyWith(
                        color: subInkColor,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (isSharedNote)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: Tooltip(
                        message: viewerShareEntry != null
                            ? 'Shared with you (${viewerShareEntry!.permission.label})'
                            : 'Shared with ${note.shares.length} ${note.shares.length == 1 ? 'person' : 'people'}',
                        child: Icon(
                          Icons.people_alt_rounded,
                          key: Key('note-shared-indicator-${note.id}'),
                          size: 16,
                          color: inkColor,
                        ),
                      ),
                    ),
                  if (note.isPasswordProtected)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: Tooltip(
                        message: isLockedContent
                            ? 'Password-protected (Locked)'
                            : 'Password-protected (Unlocked)',
                        child: Icon(
                          isLockedContent
                              ? Icons.lock_rounded
                              : Icons.lock_open_rounded,
                          key: Key('note-lock-indicator-${note.id}'),
                          size: 16,
                          color: inkColor,
                        ),
                      ),
                    ),
                  if (note.status != NoteStatus.normal)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: Container(
                        key: Key('note-status-badge-${note.id}'),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: inkColor.withValues(alpha: 0.10),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          note.status.label,
                          style: text.labelSmall?.copyWith(
                            fontSize: 10,
                            fontWeight: FontWeight.w700,
                            color: inkColor,
                          ),
                        ),
                      ),
                    ),
                  if (note.attachments.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: Tooltip(
                        message:
                            '${note.attachments.length} ${note.attachments.length == 1 ? 'attachment' : 'attachments'}',
                        child: Container(
                          key: Key('note-attachment-indicator-${note.id}'),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: inkColor.withValues(alpha: 0.10),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                Icons.attach_file_rounded,
                                size: 12,
                                color: inkColor,
                              ),
                              const SizedBox(width: 2),
                              Text(
                                '${note.attachments.length}',
                                style: text.labelSmall?.copyWith(
                                  fontSize: 10,
                                  fontWeight: FontWeight.w700,
                                  color: inkColor,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.only(right: 4),
                    child: NoteSyncStatusIndicator(status: note.syncStatus),
                  ),
                  if (note.isPinned)
                    Padding(
                      padding: const EdgeInsets.only(right: 4),
                      child: Icon(
                        Icons.push_pin_rounded,
                        key: Key('note-pin-indicator-${note.id}'),
                        size: 16,
                        color: inkColor,
                      ),
                    ),
                  PopupMenuButton<String>(
                    tooltip: 'Note actions',
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(minWidth: 140),
                    iconSize: 19,
                    icon: Icon(Icons.more_horiz_rounded, color: subInkColor),
                    onSelected: (value) {
                      if (value == 'pin') onTogglePin();
                      if (value == 'delete') onDelete();
                    },
                    itemBuilder: (context) => [
                      PopupMenuItem(
                        value: 'pin',
                        child: Text(note.isPinned ? 'Unpin note' : 'Pin note'),
                      ),
                      const PopupMenuItem(
                        value: 'delete',
                        child: Text('Delete note'),
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(
                    child: Text(
                      note.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: text.titleLarge?.copyWith(
                        fontSize: 17 * fontScale,
                        fontWeight: FontWeight.w700,
                        color: inkColor,
                        height: 1.25,
                      ),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Container(
                    width: 26,
                    height: 26,
                    decoration: BoxDecoration(
                      color: inkColor,
                      borderRadius: BorderRadius.circular(7),
                    ),
                    child: const Icon(
                      Icons.edit_outlined,
                      size: 14,
                      color: Colors.white,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.sm + 2),
              Expanded(
                child: isLockedContent
                    ? Row(
                        key: Key('note-locked-placeholder-${note.id}'),
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                            Icons.lock_outline_rounded,
                            size: 15,
                            color: subInkColor,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              'Protected note — enter password to view',
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                              style: text.bodySmall?.copyWith(
                                color: subInkColor,
                                fontSize:
                                    (text.bodySmall?.fontSize ?? 12) *
                                    fontScale,
                                fontStyle: FontStyle.italic,
                                height: 1.5,
                              ),
                            ),
                          ),
                        ],
                      )
                    : Text(
                        note.content,
                        maxLines: 4,
                        overflow: TextOverflow.ellipsis,
                        style: text.bodySmall?.copyWith(
                          color: subInkColor,
                          fontSize:
                              (text.bodySmall?.fontSize ?? 12) * fontScale,
                          height: 1.55,
                        ),
                      ),
              ),
              if (viewerShareEntry != null) ...[
                const SizedBox(height: 6),
                Row(
                  key: Key('note-shared-meta-${note.id}'),
                  children: [
                    Container(
                      key: Key('note-share-permission-badge-${note.id}'),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: inkColor.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        viewerShareEntry!.permission.label,
                        style: text.labelSmall?.copyWith(
                          color: inkColor,
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        'By ${viewerShareEntry!.sharedByEmail} • ${_formatShortDate(viewerShareEntry!.sharedAt)}',
                        key: Key('note-shared-by-${note.id}'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: text.labelSmall?.copyWith(
                          color: subInkColor,
                          fontSize: 10,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
              const SizedBox(height: AppSpacing.sm),
              Row(
                children: [
                  Icon(Icons.access_time_rounded, size: 14, color: subInkColor),
                  const SizedBox(width: 5),
                  Text(
                    _formatDate(note.updatedAt),
                    style: text.labelSmall?.copyWith(
                      color: subInkColor,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const Spacer(),
                  if (note.labels.isNotEmpty)
                    Flexible(
                      child: Wrap(
                        spacing: 4,
                        runSpacing: 4,
                        children: note.labels
                            .take(2)
                            .map((label) => _NoteLabelBadge(label: label))
                            .toList(),
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _NoteListTile extends StatelessWidget {
  const _NoteListTile({
    required this.note,
    required this.isUnlocked,
    this.fontScale = 1,
    required this.onTap,
    required this.onTogglePin,
    required this.onDelete,
    this.viewerShareEntry,
  });

  final Note note;
  final bool isUnlocked;
  final NoteShareEntry? viewerShareEntry;
  final double fontScale;
  final VoidCallback onTap;
  final VoidCallback onTogglePin;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final text = context.text;
    final cardFill = tokens.noteCardFill(note.colorIndex);
    const inkColor = AppColors.charcoal;
    final subInkColor = AppColors.charcoal.withValues(alpha: 0.68);
    final isLockedContent = note.isPasswordProtected && !isUnlocked;
    final isSharedNote = note.isShared || viewerShareEntry != null;

    return Material(
      color: cardFill,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
          color: note.isPinned
              ? inkColor.withValues(alpha: 0.45)
              : inkColor.withValues(alpha: 0.08),
        ),
      ),
      child: InkWell(
        key: Key('note-tile-${note.id}'),
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 14, 10, 14),
          child: Row(
            children: [
              Container(
                width: 28,
                height: 28,
                decoration: BoxDecoration(
                  color: inkColor,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(
                  isLockedContent
                      ? Icons.lock_outline_rounded
                      : Icons.edit_outlined,
                  color: Colors.white,
                  size: 15,
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            note.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: text.titleMedium?.copyWith(
                              fontWeight: FontWeight.w700,
                              color: inkColor,
                              fontSize:
                                  (text.titleMedium?.fontSize ?? 15) *
                                  fontScale,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        NoteSyncStatusIndicator(status: note.syncStatus),
                        if (isSharedNote) ...[
                          const SizedBox(width: 6),
                          Icon(
                            Icons.people_alt_rounded,
                            key: Key('note-tile-shared-indicator-${note.id}'),
                            color: inkColor,
                            size: 15,
                          ),
                        ],
                        if (note.isPasswordProtected) ...[
                          const SizedBox(width: 6),
                          Icon(
                            isLockedContent
                                ? Icons.lock_rounded
                                : Icons.lock_open_rounded,
                            key: Key('note-tile-lock-indicator-${note.id}'),
                            color: inkColor,
                            size: 15,
                          ),
                        ],
                        if (note.status != NoteStatus.normal) ...[
                          const SizedBox(width: 6),
                          Container(
                            key: Key('note-tile-status-badge-${note.id}'),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: inkColor.withValues(alpha: 0.10),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              note.status.label,
                              style: text.labelSmall?.copyWith(
                                fontSize: 10,
                                fontWeight: FontWeight.w700,
                                color: inkColor,
                              ),
                            ),
                          ),
                        ],
                        if (note.attachments.isNotEmpty) ...[
                          const SizedBox(width: 6),
                          Container(
                            key: Key(
                              'note-tile-attachment-indicator-${note.id}',
                            ),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: inkColor.withValues(alpha: 0.10),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(
                                  Icons.attach_file_rounded,
                                  size: 12,
                                  color: inkColor,
                                ),
                                const SizedBox(width: 2),
                                Text(
                                  '${note.attachments.length}',
                                  style: text.labelSmall?.copyWith(
                                    fontSize: 10,
                                    fontWeight: FontWeight.w700,
                                    color: inkColor,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                        if (note.isPinned) ...[
                          const SizedBox(width: 7),
                          Icon(
                            Icons.push_pin_rounded,
                            key: Key('note-tile-pin-indicator-${note.id}'),
                            color: inkColor,
                            size: 15,
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      isLockedContent
                          ? 'Protected note — enter password to view'
                          : note.content,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: text.bodySmall?.copyWith(
                        color: subInkColor,
                        fontSize: (text.bodySmall?.fontSize ?? 12) * fontScale,
                        fontStyle: isLockedContent
                            ? FontStyle.italic
                            : FontStyle.normal,
                      ),
                    ),
                    if (viewerShareEntry != null) ...[
                      const SizedBox(height: 4),
                      Text(
                        '${viewerShareEntry!.permission.label} • Shared by ${viewerShareEntry!.sharedByEmail} (${_formatShortDate(viewerShareEntry!.sharedAt)})',
                        key: Key('note-tile-shared-by-${note.id}'),
                        style: text.labelSmall?.copyWith(
                          color: subInkColor,
                          fontSize: 10,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                    if (note.labels.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: note.labels
                            .take(3)
                            .map((label) => _NoteLabelBadge(label: label))
                            .toList(),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Text(
                _formatDate(note.updatedAt),
                style: text.labelSmall?.copyWith(color: subInkColor),
              ),
              PopupMenuButton<String>(
                tooltip: 'Note actions',
                onSelected: (value) {
                  if (value == 'pin') onTogglePin();
                  if (value == 'delete') onDelete();
                },
                itemBuilder: (context) => [
                  PopupMenuItem(
                    value: 'pin',
                    child: Text(note.isPinned ? 'Unpin note' : 'Pin note'),
                  ),
                  const PopupMenuItem(
                    value: 'delete',
                    child: Text('Delete note'),
                  ),
                ],
                icon: Icon(Icons.more_horiz_rounded, color: subInkColor),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _NoteLabelBadge extends StatelessWidget {
  const _NoteLabelBadge({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: AppColors.charcoal.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        label,
        style: context.text.labelSmall?.copyWith(
          color: AppColors.charcoal,
          fontSize: 10,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

String _formatShortDate(DateTime date) {
  final day = date.day.toString().padLeft(2, '0');
  final month = date.month.toString().padLeft(2, '0');
  return '$day/$month/${date.year}';
}

String _formatDate(DateTime date) {
  final now = DateTime.now();
  final dateOnly = DateTime(date.year, date.month, date.day);
  final today = DateTime(now.year, now.month, now.day);
  if (dateOnly == today) {
    return 'Today';
  }
  if (dateOnly == today.subtract(const Duration(days: 1))) {
    return 'Yesterday';
  }
  const months = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];
  return '${months[date.month - 1]} ${date.day}';
}
