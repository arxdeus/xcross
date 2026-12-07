// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:propertylistserialization/propertylistserialization.dart';

/// Binary property lists open with this 8-byte magic; anything else is XML.
@internal
const String binaryPlistMagic = 'bplist00';

/// Decodes either property-list flavour.
///
/// Throws when [bytes] is neither, which every caller turns into its own
/// path-qualified error.
@internal
@useResult
Object decodePropertyList(Uint8List bytes) =>
    bytes.length >= 8 && ascii.decode(bytes.sublist(0, 8)) == binaryPlistMagic
    ? PropertyListSerialization.propertyListWithData(
        ByteData.sublistView(bytes),
      )
    : PropertyListSerialization.propertyListWithString(utf8.decode(bytes));
