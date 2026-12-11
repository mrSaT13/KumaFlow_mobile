import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

/// Pluggable HTTP layer so the core can run on mobile, desktop, tests or web.
abstract class PodcastHttpClient {
  Future<String> getString(String url, {Map<String, String>? headers});
}

/// `dart:io` implementation with the same 30s timeout + one retry on socket
/// errors that the mobile app used. TLS verification is disabled by default
/// because some podcast hosts serve broken/self-signed chains; pass
/// `allowBadCertificates: false` on platforms/projects where that matters.
class IoPodcastHttpClient implements PodcastHttpClient {
  IoPodcastHttpClient({
    this.timeout = const Duration(seconds: 30),
    this.allowBadCertificates = true,
  });

  final Duration timeout;
  final bool allowBadCertificates;

  @override
  Future<String> getString(String url, {Map<String, String>? headers}) async {
    final uri = Uri.parse(url.trim());

    Future<http.Response> doFetch() async {
      final httpClient = HttpClient()..connectionTimeout = timeout;
      if (allowBadCertificates) {
        httpClient.badCertificateCallback = (cert, host, port) => true;
      }
      final ioClient = IOClient(httpClient);
      try {
        return await ioClient.get(uri, headers: headers ?? defaultHeaders)
            .timeout(timeout);
      } finally {
        ioClient.close();
      }
    }

    http.Response resp;
    try {
      resp = await doFetch();
    } on TimeoutException catch (e) {
      throw TimeoutException('Timeout (${timeout.inSeconds}s) for $url: $e');
    } on SocketException {
      await Future.delayed(const Duration(seconds: 1));
      try {
        resp = await doFetch();
      } catch (e2) {
        throw Exception('SocketException: $e2 (host: ${uri.host})');
      }
    }
    if (resp.statusCode != 200) throw Exception('HTTP ${resp.statusCode}');
    return resp.body;
  }

  static const defaultHeaders = {
    'User-Agent': 'KumaFlow/1.0 (Podcast)',
    'Accept':
        'text/html,application/xhtml+xml,application/xml,application/rss+xml,*/*;q=0.8',
    'Accept-Language': 'ru,en;q=0.8',
  };
}

/// Lightweight cross-platform client (no broken-cert bypass) for catalogs.
class SimplePodcastHttpClient implements PodcastHttpClient {
  SimplePodcastHttpClient({this.timeout = const Duration(seconds: 10)});

  final Duration timeout;

  @override
  Future<String> getString(String url, {Map<String, String>? headers}) async {
    final resp = await http
        .get(Uri.parse(url), headers: headers ?? const {'Accept': '*/*'})
        .timeout(timeout);
    if (resp.statusCode != 200) throw Exception('HTTP ${resp.statusCode}');
    return resp.body;
  }
}
