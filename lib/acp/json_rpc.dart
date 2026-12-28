/// Error of a JSON-RPC request, as MCP answers it.
class RpcError implements Exception {
  const RpcError(this.code, this.message, [this.data]);

  static const parseError = -32700;
  static const invalidRequest = -32600;
  static const methodNotFound = -32601;
  static const invalidParams = -32602;

  final int code;
  final String message;
  final Object? data;

  Map<String, dynamic> toJson() => {
    'code': code,
    'message': message,
    if (data != null) 'data': data,
  };

  @override
  String toString() => message;
}
