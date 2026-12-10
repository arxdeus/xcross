import 'package:cli_kit/shared/logging/logging.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/errors/errors.dart';

/// A stable, user-facing build diagnostic code.
@internal
final class DiagnosticCode {
  const DiagnosticCode(this.code);

  final String code;
}

@internal
abstract final class XcrossCodes {
  static const buildEntitlementsUnreadable = DiagnosticCode(
    'build.entitlements_unreadable',
  );
}

/// Collects warnings for one Flutter build and reports their codes in logs.
@internal
final class BuildWarnings {
  BuildWarnings(this.log);

  final Log log;
  final _items = <({String code, String subject, String message})>[];

  void warn(
    DiagnosticCode code, {
    required String subject,
    required String message,
  }) {
    _items.add((code: code.code, subject: subject, message: message));
    log.logWarn('[${code.code}] $message');
  }

  List<String> get codes => _items.map((item) => item.code).toList();
}

/// Formats a coded error consistently for the CLI.
@internal
XcrossError codedError(DiagnosticCode code, String message, {String? hint}) =>
    XcrossError('[${code.code}] $message${hint == null ? '' : '\nhint: $hint'}');
