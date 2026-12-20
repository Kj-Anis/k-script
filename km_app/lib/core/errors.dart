/// Errors that travel between the API, the pipeline and the UI.
library;

/// An HTTP (or transport) failure. `status == 0` means the request never
/// reached GitHub: the network or the TLS trust store is broken, not the token.
class ApiError implements Exception {
  const ApiError(this.status, this.path, this.message);

  final int status;
  final String path;
  final String message;

  @override
  String toString() => 'HTTP $status $path: $message';
}

/// GitHub refuses Codespaces usage for the account until the monthly reset.
class QuotaBlocked implements Exception {
  const QuotaBlocked(this.message);

  final String message;

  @override
  String toString() => message;
}

/// A pipeline step failed. Same role as the CLI's `RuntimeError`.
class PipelineException implements Exception {
  const PipelineException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// The user stopped the run; thrown at the next safe step boundary.
class CancelledException implements Exception {
  const CancelledException([this.message = 'cancelled']);

  final String message;

  @override
  String toString() => message;
}

/// Messages GitHub sends when the monthly Codespaces budget is gone.
final RegExp quotaPattern = RegExp(
  r'out of monthly|monthly free|free usage|budget|spending limit|'
  r'codespaces usage|quota|included (codespaces )?(hours|storage)|'
  r'billing issue|usage of this codespace is currently disallowed|'
  r'usage not allowed',
  caseSensitive: false,
);

/// 402 is the reliable answer; the text is kept for older replies.
bool isQuotaError(Object error) {
  if (error is ApiError) {
    return error.status == 402 || quotaPattern.hasMatch(error.message);
  }
  return false;
}

/// Appwrite plan/usage/rate limit signals. The fleet table can fail over to a
/// second cloned project when the first project is out of quota or requests.
bool isAppwriteLimitError(Object error) {
  if (error is! ApiError) {
    return false;
  }
  if (error.status == 402 || error.status == 429) {
    return true;
  }
  if (error.status == 400 || error.status == 403 || error.status == 503) {
    final message = error.message.toLowerCase();
    return RegExp(
      r'quota|limit|rate|too many|credit|plan|bandwidth|requests',
    ).hasMatch(message);
  }
  return false;
}

/// The message to show when a TLS handshake failed on a trimmed store.
String tlsHelp(String reason) {
  if (reason.contains('certificate has expired') ||
      reason.contains('certificate is not yet valid')) {
    return '$reason (the device clock is wrong: sync the time, then retry)';
  }
  const hints = [
    'CERTIFICATE_VERIFY_FAILED',
    'certificate verify failed',
    'unable to get local issuer',
    'unable to get issuer certificate',
    'self-signed certificate',
    'unable to verify the first certificate',
  ];
  if (hints.any(reason.contains)) {
    return '$reason (no usable CA store: add a PEM bundle in Settings, or '
        'disable verification as a last resort)';
  }
  return reason;
}
