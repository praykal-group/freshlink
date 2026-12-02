import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';

class DownloadProgress {
  const DownloadProgress(this.received, this.total, this.bytesPerSecond);
  final int received;
  final int total;
  final double bytesPerSecond;
  double get fraction => total <= 0 ? 0 : (received / total).clamp(0, 1);
}

class DownloadFailed implements Exception {
  const DownloadFailed(this.message);
  final String message;
  @override
  String toString() => 'DownloadFailed: $message';
}

/// Resumable APK download (Section 12.4): writes `<code>.apk.part`, continues with a Range header
/// after a network loss, up to [maxRetries] automatic retries; the part file is kept so a manual
/// Retry resumes too. A plain Dio: no API token ever goes to the download host.
class UpdateDownloader {
  UpdateDownloader(this.dio, {this.maxRetries = 3, this.retryDelay = const Duration(seconds: 2)});

  final Dio dio;
  final int maxRetries;
  final Duration retryDelay;

  Future<File> download({
    required String url,
    required File part,
    required File target,
    required int expectedSize,
    void Function(DownloadProgress)? onProgress,
    CancelToken? cancel,
  }) async {
    var failures = 0;
    while (true) {
      try {
        await _attempt(url, part, expectedSize, onProgress, cancel);
        if (await target.exists()) await target.delete();
        return part.rename(target.path);
      } on DioException catch (e) {
        if (CancelToken.isCancel(e)) rethrow;
        failures++;
        if (failures > maxRetries) throw DownloadFailed(e.message ?? e.type.name);
        await Future<void>.delayed(retryDelay * failures);
      } on FileSystemException catch (e) {
        throw DownloadFailed(e.message);
      } on IOException catch (e) {
        // a dropped connection can surface from the body stream as a SocketException / HttpException
        failures++;
        if (failures > maxRetries) throw DownloadFailed('$e');
        await Future<void>.delayed(retryDelay * failures);
      }
    }
  }

  Future<void> _attempt(String url, File part, int expected, void Function(DownloadProgress)? onProgress, CancelToken? cancel) async {
    var have = await part.exists() ? await part.length() : 0;
    if (expected > 0 && have > expected) {
      await part.delete();
      have = 0;
    }
    if (expected > 0 && have == expected) return;

    final res = await dio.get<ResponseBody>(
      url,
      cancelToken: cancel,
      options: Options(
        responseType: ResponseType.stream,
        followRedirects: true,
        headers: {if (have > 0) HttpHeaders.rangeHeader: 'bytes=$have-'},
        validateStatus: (s) => s == 200 || s == 206 || s == 416,
      ),
    );
    if (res.statusCode == 416) {
      // the part file does not fit the asset any more: start again
      await part.delete();
      throw DioException(requestOptions: res.requestOptions, message: 'range not satisfiable', type: DioExceptionType.badResponse);
    }
    final resumed = res.statusCode == 206;
    if (!resumed) have = 0; // server ignored Range: start over
    final sink = part.openWrite(mode: resumed ? FileMode.append : FileMode.write);
    final watch = Stopwatch()..start();
    var received = have;
    var sinceStart = 0;
    try {
      await for (final chunk in res.data!.stream) {
        sink.add(chunk);
        received += chunk.length;
        sinceStart += chunk.length;
        final secs = watch.elapsedMilliseconds / 1000;
        onProgress?.call(DownloadProgress(received, expected, secs > 0 ? sinceStart / secs : 0));
      }
    } finally {
      await sink.flush();
      await sink.close();
    }
    if (expected > 0 && received != expected) {
      throw DioException(requestOptions: res.requestOptions, message: 'incomplete download ($received of $expected bytes)', type: DioExceptionType.connectionError);
    }
  }
}

/// SHA-256 of a file, streamed (the APK is tens of MB).
Future<String> sha256OfFile(File f) async {
  final out = _DigestSink();
  final input = sha256.startChunkedConversion(out);
  await for (final chunk in f.openRead()) {
    input.add(chunk);
  }
  input.close();
  return out.value.toString();
}

class _DigestSink implements Sink<Digest> {
  late Digest value;
  @override
  void add(Digest data) => value = data;
  @override
  void close() {}
}
