import 'package:dio/dio.dart';

import 'update_check_native_error_stub.dart'
    if (dart.library.io) 'update_check_native_error_io.dart';

/// Only the public update GET may use this policy. Certificate, cancellation,
/// parsing and authorization failures must never be bypassed by another host.
bool isRecoverableUpdateCheck(Object error) {
  if (error is! DioException) return isUpdateSocketError(error);
  if (error.type == DioExceptionType.badCertificate ||
      error.type == DioExceptionType.cancel ||
      isUpdateTlsError(error.error)) {
    return false;
  }
  final status = error.response?.statusCode;
  if (status != null) return [408, 500, 502, 503, 504].contains(status);
  return error.type == DioExceptionType.connectionError ||
      error.type == DioExceptionType.connectionTimeout ||
      error.type == DioExceptionType.sendTimeout ||
      error.type == DioExceptionType.receiveTimeout ||
      isUpdateSocketError(error.error);
}

String updateCheckFailureStage(Object error) {
  if (error is DioException) {
    if (error.type == DioExceptionType.badCertificate ||
        isUpdateTlsError(error.error)) {
      return 'tls';
    }
    if (error.response != null) return 'http_${error.response!.statusCode}';
    final socket = updateSocketStage(error.error);
    if (socket != null) return socket;
    return error.type.name;
  }
  if (isUpdateSocketError(error)) return updateSocketStage(error)!;
  return error is FormatException ? 'manifest' : 'local';
}
