import 'dart:async';
import 'dart:convert';

/// One bidirectional JSON-RPC channel: every string is one whole message.
abstract class AcpTransport {
  /// Incoming messages. Closes when the peer goes away.
  Stream<String> get incoming;

  void send(String message);

  Future<void> close();

  /// Human-readable reason of the last disconnect (stderr tail, close code).
  String? get closeReason => null;
}

class RpcError implements Exception {
  const RpcError(this.code, this.message, [this.data]);

  static const parseError = -32700;
  static const invalidRequest = -32600;
  static const methodNotFound = -32601;
  static const invalidParams = -32602;
  static const internalError = -32603;
  static const requestCancelled = -32800;
  static const authRequired = -32000;
  static const resourceNotFound = -32002;

  final int code;
  final String message;
  final Object? data;

  Map<String, dynamic> toJson() => {
    'code': code,
    'message': message,
    if (data != null) 'data': data,
  };

  @override
  String toString() {
    final d = data;
    final details = d is Map ? d['details'] ?? d['message'] : d;
    return details is String && details.isNotEmpty && details != message
        ? '$message: $details'
        : message;
  }
}

/// The connection went away before the answer arrived.
class RpcClosed implements Exception {
  const RpcClosed([this.reason]);
  final String? reason;
  @override
  String toString() => reason == null || reason!.isEmpty
      ? 'Connection closed'
      : 'Connection closed: $reason';
}

/// An incoming request being handled; [onCancel] completes when the peer
/// sends `$/cancel_request` for it.
class RpcRequestContext {
  RpcRequestContext(this.id);
  final Object? id;
  final Completer<void> _cancel = Completer<void>();
  bool get isCancelled => _cancel.isCompleted;
  Future<void> get onCancel => _cancel.future;
  void _cancelNow() {
    if (!_cancel.isCompleted) _cancel.complete();
  }
}

/// An outgoing request that can be cancelled.
class RpcCall {
  RpcCall(this.id, this.response, this._peer);
  final int id;
  final Future<dynamic> response;
  final JsonRpcPeer _peer;

  /// Best effort: the peer may still answer normally.
  void cancel() => _peer.notify(r'$/cancel_request', {'requestId': id});
}

typedef RpcRequestHandler = FutureOr<Object?> Function(
  String method,
  Map<String, dynamic> params,
  RpcRequestContext context,
);
typedef RpcNotificationHandler = void Function(
  String method,
  Map<String, dynamic> params,
);

/// JSON-RPC 2.0 over an [AcpTransport], both directions at once.
/// Notifications are delivered in order and before the completion of any
/// response that arrives after them.
class JsonRpcPeer {
  JsonRpcPeer(
    this.transport, {
    required this.onRequest,
    required this.onNotification,
    this.onClosed,
  }) {
    _sub = transport.incoming.listen(
      _receive,
      onError: (Object e) => _closed('$e'),
      onDone: () => _closed(transport.closeReason),
    );
  }

  final AcpTransport transport;
  final RpcRequestHandler onRequest;
  final RpcNotificationHandler onNotification;
  final void Function(String? reason)? onClosed;

  late final StreamSubscription<String> _sub;
  final Map<int, Completer<dynamic>> _pending = {};
  final Map<Object, RpcRequestContext> _active = {};
  int _nextId = 1;
  bool _isClosed = false;
  bool get isClosed => _isClosed;

  RpcCall call(String method, [Map<String, dynamic>? params]) {
    final id = _nextId++;
    final completer = Completer<dynamic>();
    if (_isClosed) {
      completer.completeError(RpcClosed(transport.closeReason));
    } else {
      _pending[id] = completer;
      _send({
        'jsonrpc': '2.0',
        'id': id,
        'method': method,
        'params': params ?? const <String, dynamic>{},
      });
    }
    return RpcCall(id, completer.future, this);
  }

  Future<dynamic> request(String method, [Map<String, dynamic>? params]) =>
      call(method, params).response;

  void notify(String method, [Map<String, dynamic>? params]) {
    if (_isClosed) return;
    _send({
      'jsonrpc': '2.0',
      'method': method,
      'params': params ?? const <String, dynamic>{},
    });
  }

  void _send(Map<String, dynamic> message) {
    try {
      transport.send(jsonEncode(message));
    } catch (e) {
      _closed('$e');
    }
  }

  void _receive(String raw) {
    if (raw.trim().isEmpty) return;
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      _send({
        'jsonrpc': '2.0',
        'id': null,
        'error': const RpcError(RpcError.parseError, 'Parse error').toJson(),
      });
      return;
    }
    if (decoded is! Map<String, dynamic>) {
      // ACP has no batches
      _send({
        'jsonrpc': '2.0',
        'id': null,
        'error': const RpcError(
          RpcError.invalidRequest,
          'Invalid request',
        ).toJson(),
      });
      return;
    }
    final method = decoded['method'];
    if (method is String) {
      final params = decoded['params'];
      final map = params is Map<String, dynamic>
          ? params
          : const <String, dynamic>{};
      if (decoded.containsKey('id') && decoded['id'] != null) {
        _handleRequest(decoded['id'] as Object, method, map);
      } else if (method == r'$/cancel_request') {
        _active[map['requestId']]?._cancelNow();
      } else {
        try {
          onNotification(method, map);
        } catch (_) {
          // a malformed notification must not take the connection down
        }
      }
      return;
    }
    final completer = _pending.remove(decoded['id']);
    if (completer == null) return;
    final error = decoded['error'];
    if (error is Map) {
      completer.completeError(
        RpcError(
          (error['code'] as num?)?.toInt() ?? RpcError.internalError,
          '${error['message'] ?? 'Unknown error'}',
          error['data'],
        ),
      );
    } else {
      completer.complete(decoded['result']);
    }
  }

  Future<void> _handleRequest(
    Object id,
    String method,
    Map<String, dynamic> params,
  ) async {
    final context = RpcRequestContext(id);
    _active[id] = context;
    Map<String, dynamic> reply;
    try {
      final result = await onRequest(method, params, context);
      reply = {'result': result ?? const <String, dynamic>{}};
    } on RpcError catch (e) {
      reply = {'error': e.toJson()};
    } on TypeError catch (e) {
      reply = {
        'error': RpcError(
          RpcError.invalidParams,
          'Invalid params',
          '$e',
        ).toJson(),
      };
    } catch (e) {
      reply = {
        'error': RpcError(
          RpcError.internalError,
          'Internal error',
          '$e',
        ).toJson(),
      };
    }
    _active.remove(id);
    if (!_isClosed) _send({'jsonrpc': '2.0', 'id': id, ...reply});
  }

  void _closed(String? reason) {
    if (_isClosed) return;
    _isClosed = true;
    _sub.cancel();
    for (final c in _active.values.toList()) {
      c._cancelNow();
    }
    _active.clear();
    final pending = _pending.values.toList();
    _pending.clear();
    for (final c in pending) {
      c.completeError(RpcClosed(reason));
    }
    onClosed?.call(reason);
  }

  Future<void> close() async {
    _closed(null);
    await transport.close();
  }
}
