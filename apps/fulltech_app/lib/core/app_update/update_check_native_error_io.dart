import 'dart:io';

bool isUpdateSocketError(Object? error) => error is SocketException;
bool isUpdateTlsError(Object? error) => error is TlsException;
String? updateSocketStage(Object? error) {
  if (error is! SocketException) return null;
  final code = error.osError?.errorCode;
  return [11001, 11002, 11004].contains(code) ||
          error.message.contains('Failed host lookup')
      ? 'dns${code == null ? '' : '_$code'}'
      : 'socket';
}
