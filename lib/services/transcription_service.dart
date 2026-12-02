import 'dart:io';

import 'package:dio/dio.dart';

class TranscriptionService {
  TranscriptionService({Dio? dio}) : _dio = dio ?? Dio();

  final Dio _dio;

  /// The API key for Groq.
  
  static const String _apiKey = '';
  static const String _endpoint =
      'https://api.groq.com/openai/v1/audio/transcriptions';

  static const int maxBytes = 25 * 1024 * 1024;
  static const String model = 'whisper-large-v3-turbo';

  Future<Transcript> transcribe(
    File file, {
    String? language,
    void Function(double progress)? onUploadProgress,
    CancelToken? cancelToken,
  }) async {
    if (_apiKey.isEmpty) {
      throw const TranscriptionException(
          'Missing GROQ_API_KEY. Run with --dart-define=GROQ_API_KEY=...');
    }

    final int size = await file.length();
    if (size > maxBytes) {
      throw TranscriptionException(
          'File is ${(size / 1048576).toStringAsFixed(1)} MB. '
          'The free tier accepts up to 25 MB per upload.');
    }

    final form = FormData.fromMap({
      'file': await MultipartFile.fromFile(
        file.path,
        filename: file.uri.pathSegments.last,
      ),
      'model': model,
      'response_format': 'verbose_json',
      'timestamp_granularities[]': ['word', 'segment'],
      if (language != null) 'language': language,
    });

    try {
      final res = await _dio.post<Map<String, dynamic>>(
        _endpoint,
        data: form,
        cancelToken: cancelToken,
        options: Options(
          headers: {'Authorization': 'Bearer $_apiKey'},
          // Transcribing a long file can take a while.
          receiveTimeout: const Duration(minutes: 10),
          sendTimeout: const Duration(minutes: 10),
        ),
        onSendProgress: (sent, total) {
          if (total > 0) onUploadProgress?.call(sent / total);
        },
      );
      return Transcript.fromGroq(res.data ?? const {});
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        throw const TranscriptionException('Cancelled.');
      }
      final int? code = e.response?.statusCode;
      if (code == 429) {
        throw const TranscriptionException(
            'Rate limit reached. Wait a while and try again.');
      }
      final data = e.response?.data;
      final String detail = data is Map && data['error'] is Map
          ? '${data['error']['message']}'
          : (e.message ?? 'Network error');
      throw TranscriptionException('Transcription failed ($code): $detail');
    }
  }
}

class TranscriptionException implements Exception {
  final String message;
  const TranscriptionException(this.message);
  @override
  String toString() => message;
}

// ---------- models ----------

/// One word with timing. Feeds the Transcript page highlight and tap-to-seek.
class TWord {
  final String text;
  final double start; // seconds
  final double end;
  const TWord(this.text, this.start, this.end);

  Map<String, dynamic> toJson() => {'t': text, 's': start, 'e': end};
  factory TWord.fromJson(Map<String, dynamic> j) => TWord(
      '${j['t']}', (j['s'] as num).toDouble(), (j['e'] as num).toDouble());
}

/// A block of text (a sentence or short paragraph) with its words.
/// Whisper on Groq does not label speakers, so [speaker] stays null until you
/// add a diarization step or let the user label segments in the Speakers page.
class TSegment {
  final double start;
  final double end;
  final String text;
  final List<TWord> words;
  String? speaker;
  TSegment(this.start, this.end, this.text, this.words, {this.speaker});

  Map<String, dynamic> toJson() => {
        's': start,
        'e': end,
        'text': text,
        'speaker': speaker,
        'words': words.map((w) => w.toJson()).toList(),
      };
  factory TSegment.fromJson(Map<String, dynamic> j) => TSegment(
        (j['s'] as num).toDouble(),
        (j['e'] as num).toDouble(),
        '${j['text']}',
        ((j['words'] as List?) ?? const [])
            .map((w) => TWord.fromJson(Map<String, dynamic>.from(w as Map)))
            .toList(),
        speaker: j['speaker'] as String?,
      );
}

class Transcript {
  final String text;
  final String language;
  final double duration;
  final List<TSegment> segments;
  const Transcript(this.text, this.language, this.duration, this.segments);

  Map<String, dynamic> toJson() => {
        'text': text,
        'language': language,
        'duration': duration,
        'segments': segments.map((s) => s.toJson()).toList(),
      };

  factory Transcript.fromJson(Map<String, dynamic> j) => Transcript(
        '${j['text']}',
        '${j['language']}',
        (j['duration'] as num).toDouble(),
        ((j['segments'] as List?) ?? const [])
            .map((s) => TSegment.fromJson(Map<String, dynamic>.from(s as Map)))
            .toList(),
      );

  factory Transcript.fromGroq(Map<String, dynamic> json) {
    final List words = (json['words'] as List?) ?? const [];
    final List segs = (json['segments'] as List?) ?? const [];

    final allWords = words
        .map((w) => TWord(
              '${w['word']}'.trim(),
              (w['start'] as num).toDouble(),
              (w['end'] as num).toDouble(),
            ))
        .toList();

    // Assign each word to the segment it falls in.
    final segments = <TSegment>[];
    int wi = 0;
    for (final s in segs) {
      final double st = (s['start'] as num).toDouble();
      final double en = (s['end'] as num).toDouble();
      final inSeg = <TWord>[];
      while (wi < allWords.length && allWords[wi].start < en) {
        if (allWords[wi].start >= st - 0.05) inSeg.add(allWords[wi]);
        wi++;
      }
      segments.add(TSegment(st, en, '${s['text']}'.trim(), inSeg));
    }

    // Fallback: no segments returned, keep everything as one block.
    if (segments.isEmpty && allWords.isNotEmpty) {
      segments.add(TSegment(allWords.first.start, allWords.last.end,
          '${json['text'] ?? ''}'.trim(), allWords));
    }

    return Transcript(
      '${json['text'] ?? ''}'.trim(),
      '${json['language'] ?? ''}',
      (json['duration'] as num?)?.toDouble() ?? 0,
      segments,
    );
  }
}