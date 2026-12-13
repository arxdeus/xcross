// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

part of 'pod_spec_parser.dart';

// Keep unsupported expressions opaque until selection: dynamic metadata,
// unselected subspecs and other platforms must not invalidate an iOS build.
const _dynamicValue = Object();

final _token = RegExp(
  r'''"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|#[^\n]*|<<[-~]?['"]?\w+['"]?|%w\[[^\]]*\]|%w\([^)]*\)|=>|\w+(?:\.\d+)*|\n|\S''',
);

Iterable<List<String>> _statements(String source) sync* {
  var tokens = <String>[];
  var depth = 0;
  String? terminator;
  for (final line in const LineSplitter().convert(source)) {
    if (terminator != null) {
      if (line.trim() == terminator) terminator = null;
      continue;
    }
    if (line.startsWith('=begin')) {
      terminator = '=end';
      continue;
    }
    for (final match in _token.allMatches('$line\n')) {
      final token = match[0]!;
      if (token.startsWith('#')) continue;
      if (token.startsWith('<<')) {
        terminator = RegExp(r'\w+').firstMatch(token)![0];
      }
      if (token == '\n' || token == ';') {
        if (tokens.isNotEmpty &&
            depth == 0 &&
            !const {',', '=', '=>', r'\'}.contains(tokens.last)) {
          yield tokens;
          tokens = <String>[];
        } else if (tokens.lastOrNull == r'\') {
          tokens.removeLast();
        }
        continue;
      }
      if (const {'[', '{', '('}.contains(token)) depth++;
      if (const {']', '}', ')'}.contains(token)) depth--;
      tokens.add(token);
    }
  }
  if (tokens.isNotEmpty || terminator != null) {
    throw const FormatException('Unterminated Ruby declaration');
  }
}

typedef _Scope = ({String receiver, _Fields? fields, bool conditional});

_Fields _ruby(String source) {
  final root = <String, Object?>{};
  final scopes = <_Scope>[];
  for (final tokens in _statements(source)) {
    final block = tokens.indexOf('do');
    final scope = scopes.lastOrNull;
    if (tokens.first == 'end') {
      if (scope != null) scopes.removeLast();
      continue;
    }
    if (block >= 0) {
      final receiver = tokens.length > block + 2 && tokens[block + 1] == '|'
          ? tokens[block + 2]
          : '';
      _Fields? child;
      if (const {
        'Pod::Spec.new',
        'Pod::Specification.new',
      }.contains(tokens.take(block).join())) {
        child = root;
      } else if (scope != null &&
          scope.fields != null &&
          tokens.first == scope.receiver &&
          tokens.length > 3 &&
          tokens[2] == 'subspec') {
        if (scope.conditional) _unsupported('conditional subspec');
        child = {'name': _literal(tokens.sublist(3, block))};
        final children = scope.fields!.putIfAbsent(
          'subspecs',
          () => <_Fields>[],
        );
        if (children is! List<_Fields>) _unsupported('subspecs');
        children.add(child);
      } else if (scope != null &&
          !tokens.contains('test_spec') &&
          !tokens.contains('app_spec')) {
        scopes.add((
          receiver: scope.receiver,
          fields: scope.fields,
          conditional: true,
        ));
        continue;
      }
      scopes.add((receiver: receiver, fields: child, conditional: false));
      continue;
    }
    if (const {
      'if',
      'unless',
      'case',
      'begin',
      'def',
      'while',
      'for',
      'until',
    }.contains(tokens.first)) {
      scopes.add((
        receiver: scope?.receiver ?? '',
        fields: scope?.fields,
        conditional: true,
      ));
      continue;
    }
    if (scope == null ||
        scope.fields == null ||
        tokens.length < 3 ||
        tokens.first != scope.receiver ||
        tokens[1] != '.') {
      continue;
    }
    var fields = scope.fields!;
    var index = 2;
    if (tokens.length > 4 && tokens[3] == '.') {
      if (tokens[2] != 'ios') continue;
      fields = _map(
        fields.putIfAbsent('ios', () => <String, Object?>{}),
        'ios',
      );
      index = 4;
    }
    final key = tokens[index++];
    if (index < tokens.length && tokens[index] == '=') index++;
    final value = scope.conditional
        ? _dynamicValue
        : _literal(tokens.sublist(index));
    if (key == 'dependency') {
      final args = value is List<Object?> ? value : [value];
      if (args.firstOrNull is! String) {
        fields['dependencies'] = _dynamicValue;
        continue;
      }
      final deps = fields.putIfAbsent(
        'dependencies',
        () => <String, Object?>{},
      );
      if (deps is _Fields) deps[args.first! as String] = args.skip(1).toList();
    } else {
      fields[key] = value;
    }
  }
  return root;
}

Object _literal(List<String> tokens) {
  if (tokens.isEmpty) return _dynamicValue;
  try {
    final reader = PodLiteralReader(tokens);
    final values = reader.sequence('');
    if (values.length == 1) return values.single;
    return values;
  } on FormatException {
    return _dynamicValue;
  }
}

@internal
final class PodLiteralReader {
  PodLiteralReader(this.tokens);
  final List<String> tokens;
  int offset = 0;
  String get next => offset < tokens.length ? tokens[offset] : '';
  String take() {
    if (next.isEmpty) throw const FormatException();
    return tokens[offset++];
  }

  void expect(String token) {
    if (take() != token) throw const FormatException();
  }

  List<Object> sequence(String close) {
    final values = <Object>[];
    while (next != close) {
      values.add(read());
      if (next != close) expect(',');
    }
    if (close.isNotEmpty) take();
    return values;
  }

  Object read() {
    final token = take();
    switch (token) {
      case '[':
        return sequence(']');
      case '(':
        final items = sequence(')');
        return items.length == 1 ? items.single : items;
      case '{':
        final map = <String, Object>{};
        while (next != '}') {
          final Object key;
          if (offset + 1 < tokens.length && tokens[offset + 1] == ':') {
            key = take();
            take();
          } else {
            key = read();
            expect('=>');
          }
          if (key is! String) throw const FormatException();
          map[key] = read();
          if (next != '}') expect(',');
        }
        take();
        return map;
      case ':':
        return take();
      case 'true':
        return true;
      case 'false':
        return false;
    }
    if (token.startsWith('%w')) {
      return token.substring(3, token.length - 1).trim().split(RegExp(r'\s+'));
    }
    if (token.length >= 2 && (token.startsWith("'") || token.startsWith('"'))) {
      if (token.startsWith('"') && token.contains('#{')) {
        throw const FormatException();
      }
      return token
          .substring(1, token.length - 1)
          .replaceAll('\\${token[0]}', token[0])
          .replaceAll(r'\\', r'\');
    }
    if (num.tryParse(token) != null) return token;
    throw const FormatException();
  }
}
