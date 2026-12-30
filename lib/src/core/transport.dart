import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'types.dart';

class Interrupted implements Exception {
  const Interrupted();
}

class StopSignal {
  final Set<void Function()> _listeners = {};
  bool _stopped = false;

  void check() {
    if (_stopped) throw const Interrupted();
  }

  void stop() {
    if (_stopped) return;
    _stopped = true;
    for (final listener in _listeners.toList()) {
      listener();
    }
  }

  void Function() listen(void Function() listener) {
    check();
    _listeners.add(listener);
    return () => _listeners.remove(listener);
  }
}

class RequestFailure implements Exception {
  const RequestFailure(this.message, {this.status, this.timedOut = false});
  final String message;
  final int? status;
  final bool timedOut;
}

class Packet {
  const Packet(this.body, this.type);
  final Uint8List body;
  final ContentType? type;
}

Future<Packet> request(
  Uri address, {
  Json? body,
  String? token,
  Map<String, String> headers = const {},
  StopSignal? signal,
  InternetAddress? pinnedAddress,
  Duration timeout = const Duration(seconds: 12),
  Duration? headerTimeout,
  Duration? idleTimeout,
  int maxBytes = 1024 * 1024,
  String accept = 'application/json',
  Future<void> Function(Stream<List<int>>, ContentType?)? consume,
}) async {
  signal?.check();
  final client = HttpClient()
    ..findProxy = ((_) => 'DIRECT')
    ..connectionTimeout = const Duration(seconds: 8);
  if (pinnedAddress != null) {
    client.connectionFactory = (url, _, _) async {
      final connection = await Socket.startConnect(pinnedAddress, url.port);
      Socket? raw;
      var cancelled = false;
      final secured = connection.socket.then((socket) {
        raw = socket;
        if (cancelled) {
          socket.destroy();
          throw const SocketException('Connection cancelled.');
        }
        return SecureSocket.secure(socket, host: url.host);
      });
      return ConnectionTask.fromSocket(secured, () {
        cancelled = true;
        connection.cancel();
        raw?.destroy();
      });
    };
  }
  final detach = signal?.listen(() => client.close(force: true));
  try {
    return await (() async {
      final call = await client.openUrl(body == null ? 'GET' : 'POST', address);
      call.followRedirects = false;
      call.headers.set(HttpHeaders.acceptHeader, accept);
      headers.forEach(call.headers.set);
      if (token != null && token.isNotEmpty) {
        call.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      }
      if (body != null) {
        call.headers.contentType = ContentType.json;
        call.add(utf8.encode(jsonEncode(body)));
      }
      final pendingResponse = call.close();
      final response = await (headerTimeout == null
          ? pendingResponse
          : pendingResponse.timeout(headerTimeout));
      if (response.statusCode < 200 || response.statusCode > 299) {
        throw RequestFailure(
          'Server returned HTTP ${response.statusCode}.',
          status: response.statusCode,
        );
      }
      if (response.contentLength > maxBytes) {
        throw const RequestFailure('The response exceeded the size limit.');
      }
      final bytes = BytesBuilder(copy: false);
      final blocks = idleTimeout == null
          ? response
          : response.timeout(idleTimeout);
      Stream<List<int>> bounded() async* {
        var size = 0;
        await for (final block in blocks) {
          signal?.check();
          size += block.length;
          if (size > maxBytes) {
            throw const RequestFailure('The response exceeded the size limit.');
          }
          yield block;
        }
      }

      if (consume != null) {
        await consume(bounded(), response.headers.contentType);
      } else {
        await for (final block in bounded()) {
          bytes.add(block);
        }
      }
      return Packet(bytes.takeBytes(), response.headers.contentType);
    })().timeout(timeout);
  } on TimeoutException {
    signal?.check();
    throw const RequestFailure(
      'The server exceeded the request time limit.',
      timedOut: true,
    );
  } on IOException {
    signal?.check();
    throw RequestFailure(
      'Could not connect to ${address.host}. Check the endpoint and try again.',
    );
  } finally {
    detach?.call();
    client.close(force: true);
  }
}
