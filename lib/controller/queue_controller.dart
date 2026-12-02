import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:dio/dio.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'package:verbal_crud/services/transcription_service.dart';


enum TranscriptStatus { waiting, uploading, transcribing, done, failed }

enum _Interrupt { none, requeue, remove }

class QueueTranscript {
  final String id;
  final String title;
  final String path;
  final int sizeBytes;
  final DateTime createdAt;

  TranscriptStatus status;
  double progress;
  String? error;
  DateTime? finishedAt;
  double? durationSec;
  String? language;

  // Runtime-only, never saved.
  CancelToken? _token;
  _Interrupt _interrupt = _Interrupt.none;
  double _lastNotified = 0;

  QueueTranscript({
    required this.id,
    required this.title,
    required this.path,
    required this.sizeBytes,
    required this.createdAt,
    this.status = TranscriptStatus.waiting,
    this.progress = 0,
    this.error,
    this.finishedAt,
    this.durationSec,
    this.language,
  });

  bool get isActive =>
      status == TranscriptStatus.waiting ||
      status == TranscriptStatus.uploading ||
      status == TranscriptStatus.transcribing;

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'path': path,
        'size': sizeBytes,
        'created': createdAt.millisecondsSinceEpoch,
        'status': status.name,
        'progress': progress,
        'error': error,
        'finished': finishedAt?.millisecondsSinceEpoch,
        'duration': durationSec,
        'language': language,
      };

  factory QueueTranscript.fromJson(Map<String, dynamic> j) => QueueTranscript(
        id: '${j['id']}',
        title: '${j['title']}',
        path: '${j['path']}',
        sizeBytes: (j['size'] as num?)?.toInt() ?? 0,
        createdAt: DateTime.fromMillisecondsSinceEpoch(
            (j['created'] as num?)?.toInt() ?? 0),
        status: TranscriptStatus.values.firstWhere(
          (s) => s.name == j['status'],
          orElse: () => TranscriptStatus.waiting,
        ),
        progress: (j['progress'] as num?)?.toDouble() ?? 0,
        error: j['error'] as String?,
        finishedAt: j['finished'] == null
            ? null
            : DateTime.fromMillisecondsSinceEpoch((j['finished'] as num).toInt()),
        durationSec: (j['duration'] as num?)?.toDouble(),
        language: j['language'] as String?,
      );
}

class TranscriptQueueController extends ChangeNotifier {
  TranscriptQueueController._();
  static final TranscriptQueueController instance =
      TranscriptQueueController._();

  final TranscriptionService _transcriber = TranscriptionService();
  final List<QueueTranscript> _items = [];
  QueueTranscript? _running;
  bool _paused = false;
  bool _loaded = false;
  Future<void>? _loading;

  // -------------------------- CREATE -------------------------------------------

  /// Copies the audio into the app folder, saves the item and queues it.
  /// [deleteSource] removes the original (for the Record page's temp file).
  Future<QueueTranscript> add({
    required String path,
    required String title,
    bool deleteSource = false,
  }) async {
    await ensureLoaded();
    final String id = DateTime.now().microsecondsSinceEpoch.toString();
    final root = await _root();
    final audioDir = Directory('${root.path}/audio');
    if (!await audioDir.exists()) await audioDir.create(recursive: true);

    final String ext =
        path.contains('.') ? path.substring(path.lastIndexOf('.')) : '.m4a';
    final File copy = await File(path).copy('${audioDir.path}/$id$ext');
    if (deleteSource) {
      try {
        await File(path).delete();
      } catch (_) {}
    }

    final item = QueueTranscript(
      id: id,
      title: title,
      path: copy.path,
      sizeBytes: await copy.length(),
      createdAt: DateTime.now(),
    );
    _items.insert(0, item);
    await _save();
    notifyListeners();
    _pump();
    return item;
  }

  // -------------------------- READ ---------------------------------------------

  List<QueueTranscript> get transcripts => List.unmodifiable(_items);
  List<QueueTranscript> get active => _items.where((i) => i.isActive).toList();

  List<QueueTranscript> get completed {
    final list = _items.where((i) => i.status == TranscriptStatus.done).toList();
    list.sort((a, b) => (b.finishedAt ?? b.createdAt)
        .compareTo(a.finishedAt ?? a.createdAt));
    return list;
  }

  List<QueueTranscript> get failed =>
      _items.where((i) => i.status == TranscriptStatus.failed).toList();

  bool get paused => _paused;
  bool get loaded => _loaded;

  QueueTranscript? byId(String id) {
    for (final i in _items) {
      if (i.id == id) return i;
    }
    return null;
  }

  /// Reads a finished transcript from the device, or null if missing.
  Future<Transcript?> loadTranscript(String id) async {
    try {
      final f = await _transcriptFile(id);
      if (await f.exists()) {
        return Transcript.fromJson(
            Map<String, dynamic>.from(jsonDecode(await f.readAsString()) as Map));
      }
    } catch (_) {}
    return null;
  }

  /// Loads saved items once; safe to call repeatedly.
  Future<void> ensureLoaded() => _loading ??= _load();

  Future<void> _load() async {
    try {
      final f = await _indexFile();
      if (await f.exists()) {
        final data = jsonDecode(await f.readAsString()) as List;
        for (final raw in data) {
          final item =
              QueueTranscript.fromJson(Map<String, dynamic>.from(raw as Map));
          // Interrupted by app close: start over.
          if (item.status == TranscriptStatus.uploading ||
              item.status == TranscriptStatus.transcribing) {
            item.status = TranscriptStatus.waiting;
            item.progress = 0;
          }
          // Audio missing: cannot be retried.
          if (item.status != TranscriptStatus.done &&
              !await File(item.path).exists()) {
            item.status = TranscriptStatus.failed;
            item.error = 'The audio file is no longer on this device.';
          }
          _items.add(item);
        }
      }
    } catch (_) {
      // Corrupt index: keep whatever was read so far.
    }
    _loaded = true;
    notifyListeners();
    _pump();
  }

  /// Reloads the queue from disk (re-add per-account logic here later).
  Future<void> switchUser() async {
    final r = _running;
    if (r != null) {
      r._interrupt = _Interrupt.requeue;
      r._token?.cancel();
    }
    _items.clear();
    _running = null;
    _loaded = false;
    _loading = null;
    notifyListeners();
    await ensureLoaded();
  }

  // -------------------------- UPDATE -------------------------------------------

  /// Puts a failed item back in the queue.
  void retry(QueueTranscript item) {
    if (item.status != TranscriptStatus.failed) return;
    item.status = TranscriptStatus.waiting;
    item.error = null;
    item.finishedAt = null;
    item.progress = 0;
    _save();
    notifyListeners();
    _pump();
  }

  /// Overwrites a transcript (Transcript page) on the device.
  Future<void> saveTranscript(String id, Transcript t) async {
    final f = await _transcriptFile(id);
    await f.writeAsString(jsonEncode(t.toJson()));
    notifyListeners();
    final item = byId(id);
    if (item != null) unawaited(_push(item, t)); // UPDATE the Firestore copy
  }

  /// Stops starting new items. A running upload is cancelled and re-queued; an
  /// item already being transcribed server-side is left to finish.
  void pauseAll() {
    _paused = true;
    final r = _running;
    if (r != null && r.status == TranscriptStatus.uploading) {
      r._interrupt = _Interrupt.requeue;
      r._token?.cancel();
    }
    notifyListeners();
  }

  void resumeAll() {
    _paused = false;
    notifyListeners();
    _pump();
  }

  // -------------------------- DELETE -------------------------------------------

  /// Cancels (if running) and deletes an item and its files.
  Future<void> remove(QueueTranscript item) async {
    if (!_items.contains(item)) return; // already removed

    if (identical(item, _running)) {
      item._interrupt = _Interrupt.remove;
      item._token?.cancel();
    }
    _items.remove(item);
    notifyListeners();
    await _save();
    unawaited(_deleteRemote(item.id)); // DELETE the Firestore copy

    // Local audio + transcript files.
    try {
      final a = File(item.path);
      if (await a.exists()) await a.delete();
      final t = await _transcriptFile(item.id);
      if (await t.exists()) await t.delete();
    } catch (_) {}
  }

  // -------------------------- FIRESTORE STORAGE -------------------------------------------

  DocumentReference<Map<String, dynamic>>? _remote(String id) {
    final String? uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return null; // not signed in yet
    return FirebaseFirestore.instance
        .collection('users')
        .doc(uid)
        .collection('transcripts')
        .doc(id);
  }

  /// Creates or overwrites the Firestore copy. Best effort.
  Future<void> _push(QueueTranscript item, Transcript t) async {
    try {
      await _remote(item.id)?.set({
        'title': item.title,
        'language': t.language,
        'duration': t.duration,
        'createdAt': Timestamp.fromDate(item.createdAt),
        'finishedAt': item.finishedAt == null
            ? null
            : Timestamp.fromDate(item.finishedAt!),
        'text': t.text,
        'segments': [
          for (final s in t.segments)
            {'s': s.start, 'e': s.end, 'text': s.text, 'speaker': s.speaker},
        ],
      });
    } catch (e) {
      debugPrint('Firestore save failed: $e');
    }
  }

  Future<void> _deleteRemote(String id) async {
    try {
      await _remote(id)?.delete();
    } catch (e) {
      debugPrint('Firestore delete failed: $e');
    }
  }

  // ===========================================================================
  // LOCAL STORAGE (files + jobs.json index)
  // ===========================================================================

  /// Single local folder for now (no accounts).
  Future<Directory> _root() async {
    final base = await getApplicationDocumentsDirectory();
    final dir = Directory('${base.path}/verbal/local');
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  Future<File> _indexFile() async => File('${(await _root()).path}/jobs.json');

  Future<File> _transcriptFile(String id) async {
    final dir = Directory('${(await _root()).path}/transcripts');
    if (!await dir.exists()) await dir.create(recursive: true);
    return File('${dir.path}/$id.json');
  }

  /// Writes the index to a temp file, then renames it, so a crash mid-write
  /// cannot corrupt jobs.json. Best effort.
  Future<void> _save() async {
    try {
      final f = await _indexFile();
      final tmp = File('${f.path}.tmp');
      await tmp.writeAsString(jsonEncode(_items.map((i) => i.toJson()).toList()));
      await tmp.rename(f.path);
    } catch (_) {}
  }

  // ===========================================================================
  // WORKER (one item at a time; updates each item's status)
  // ===========================================================================

  /// Starts the oldest waiting item if nothing is running.
  void _pump() {
    if (!_loaded || _paused || _running != null) return;
    for (final item in _items.reversed) {
      if (item.status == TranscriptStatus.waiting) {
        _run(item);
        return;
      }
    }
  }

  Future<void> _run(QueueTranscript item) async {
    _running = item;
    item.status = TranscriptStatus.uploading;
    item.progress = 0;
    item._lastNotified = 0;
    item.error = null;
    item._interrupt = _Interrupt.none;
    item._token = CancelToken();
    notifyListeners();

    try {
      final Transcript t = await _transcriber.transcribe(
        File(item.path),
        cancelToken: item._token,
        onUploadProgress: (p) {
          item.progress = p;
          if (p >= 1 && item.status == TranscriptStatus.uploading) {
            item.status = TranscriptStatus.transcribing;
            item._lastNotified = p;
            notifyListeners();
          } else if (p - item._lastNotified >= 0.01) {
            item._lastNotified = p;
            notifyListeners();
          }
        },
      );

      // Deleted while transcribing: save nothing.
      if (!_items.contains(item)) return;

      // Persist the result: transcript file and item state.
      final f = await _transcriptFile(item.id);
      await f.writeAsString(jsonEncode(t.toJson()));
      item.status = TranscriptStatus.done;
      item.progress = 1;
      item.finishedAt = DateTime.now();
      item.durationSec = t.duration;
      item.language = t.language;
      unawaited(_push(item, t)); // CREATE: copy the new transcript to Firestore
    } on TranscriptionException catch (e) {
      _handleStop(item, e.message);
    } catch (e) {
      _handleStop(item, 'Something went wrong. Please try again.');
    } finally {
      _running = null;
      await _save();
      notifyListeners();
      _pump();
    }
  }

  void _handleStop(QueueTranscript item, String message) {
    switch (item._interrupt) {
      case _Interrupt.requeue:
        item.status = TranscriptStatus.waiting;
        item.progress = 0;
        break;
      case _Interrupt.remove:
        break; // already removed from the list
      case _Interrupt.none:
        item.status = TranscriptStatus.failed;
        item.error = message;
        item.finishedAt = DateTime.now();
        break;
    }
  }
}