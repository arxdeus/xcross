// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';
import 'dart:typed_data';

import 'package:apple_developer_kit/host/shared/apple_host_services.dart';
import 'package:apple_developer_kit/shared/errors/errors.dart';
import 'package:apple_developer_kit/shared/signing/signing_asset.dart';
import 'package:apple_developer_kit/src/shared/signing/code_signature.dart';
import 'package:apple_developer_kit/src/shared/signing/entitlements_encoding.dart';
import 'package:apple_developer_kit/src/shared/signing/internal/signature_inputs.dart';
import 'package:apple_developer_kit/src/shared/signing/internal/single_arm64_image.dart';
import 'package:apple_developer_kit/src/shared/signing/macho_format.dart';
import 'package:meta/meta.dart';

/// Signs xcross-generated thin arm64 Mach-O files without invoking zsign.
@internal
class MachOSigner {
  MachOSigner(
    SigningAsset this.signingAsset, {
    required AppleHostServices hostServices,
  }) : _hostServices = hostServices,
       _iosFramework = false;

  /// A signer that writes ad-hoc signatures (`codesign -s -`): a code
  /// directory flagged `CS_ADHOC`, no team, an empty requirement set and an
  /// empty CMS wrapper, but real entitlement blobs and special-slot hashes.
  ///
  /// Needs no certificate, so it runs at build time on any host. Re-signers
  /// (Sideloadly, zsign, `fastlane resign`) read the entitlements back from it.
  ///
  /// [hostServices] is only needed by [signFile]; [signBytes] is pure.
  MachOSigner.adHoc({AppleHostServices? hostServices})
    : _hostServices = hostServices,
      _iosFramework = false,
      signingAsset = null;

  MachOSigner.adHocIosFramework()
    : _hostServices = null,
      _iosFramework = true,
      signingAsset = null;

  static const _frameworkPageLog2 = 14;
  static const _frameworkSignatureReserve = 18000;
  final bool _iosFramework;

  final AppleHostServices? _hostServices;

  AppleHostServices get hostServices =>
      _hostServices ??
      (throw StateError('MachOSigner.adHoc has no host services for file IO'));

  /// Null for [MachOSigner.adHoc].
  final SigningAsset? signingAsset;

  bool get _isAdHoc => signingAsset == null;

  /// Validates the complete Mach-O structure without changing [path].
  Future<void> preflight(String path) async {
    final bytes = await _read(path);
    MachOLayout.parse(SingleArm64Image.read(bytes, path), path);
  }

  /// Signs [path] through a sibling temporary file and an atomic rename.
  Future<void> signFile(
    String path, {
    required String identifier,
    required String? teamIdentifier,
    required Map<String, Object?> entitlements,
    Map<String, Object?>? derEntitlements,
    Uint8List? infoPlistBytes,
    Uint8List? infoPlistSha256,
    Uint8List? codeResourcesBytes,
    Uint8List? codeResourcesSha256,
    DateTime? signingTime,
  }) async {
    final original = await _read(path);
    final image = SingleArm64Image.read(original, path);
    final signed = signBytes(
      path: path,
      bytes: image,
      identifier: identifier,
      teamIdentifier: teamIdentifier,
      entitlements: entitlements,
      derEntitlements: derEntitlements,
      infoPlistBytes: infoPlistBytes,
      infoPlistSha256: infoPlistSha256,
      codeResourcesBytes: codeResourcesBytes,
      codeResourcesSha256: codeResourcesSha256,
      signingTime: signingTime,
    );
    final int mode;
    try {
      mode = hostServices.host.fileSystem.file(path).statSync().mode & 0xfff;
    } on Object catch (error) {
      throw AppleError('Could not stat Mach-O "$path": $error');
    }
    final temporary = hostServices.host.fileSystem.file(
      '$path.xcross-sign-$pid-${DateTime.now().microsecondsSinceEpoch}.tmp',
    );
    try {
      await temporary.writeAsBytes(
        identical(image, original)
            ? signed
            : SingleArm64Image.wrap(signed, path),
        flush: true,
      );
      hostServices.permissions.preserve(temporary.path, mode);
      await temporary.rename(hostServices.host.fileSystem.file(path).path);
    } on Object catch (error) {
      if (temporary.existsSync()) temporary.deleteSync();
      throw AppleError('Could not atomically replace "$path": $error');
    }
  }

  static Uint8List signLinkerStub(
    Uint8List bytes, {
    required String path,
    required String identifier,
  }) {
    final macho = MachOLayout.parse(bytes, path);
    _requireEmptyStub(bytes, macho, path);
    if (identifier.isEmpty || identifier.contains('\x00')) {
      machoFail(path, 'identifier', 'expected a nonempty string without NUL');
    }
    final limit = _signatureDataOffset(macho, bytes, path);
    final code = _buildCodeImage(
      bytes: bytes,
      macho: macho,
      dataOffset: limit,
      commandOffset: macho.commandsEnd,
      path: path,
    );
    Uint8List signature() {
      const csLinkerSigned = 0x20000;
      final directory = buildCodeDirectory(
        code: code,
        codeLimit: limit,
        execSegmentLimit: macho.textVmSize,
        execSegmentFlags: 0,
        identifier: identifier,
        teamIdentifier: null,
        specialSlots: const [],
        path: path,
        flags: csAdhocFlag | csLinkerSigned,
      );
      return buildSuperblob([
        SignatureSlot(type: csslotCodeDirectory, bytes: directory),
      ], path);
    }

    final size = alignUp(
      signature().length,
      linkerSignatureSizeAlignment,
      path,
      'LC_CODE_SIGNATURE.datasize',
    );
    MachOSigner.adHocIosFramework()._updateSignatureLayout(
      code,
      macho,
      macho.commandsEnd,
      limit,
      size,
      path,
    );
    final image = Uint8List(limit + size)
      ..setAll(0, code)
      ..setAll(limit, signature());
    return SingleArm64Image.wrap(image, path);
  }

  static void _requireEmptyStub(
    Uint8List bytes,
    MachOLayout macho,
    String path,
  ) {
    const text = MachHeader64.size;
    const section = text + SegmentCommand64.size;
    const page = 1 << _frameworkPageLog2;
    if (macho.fileType != 6 ||
        macho.signatureCommand != null ||
        macho.linkeditCommand != section + Section64.stride ||
        macho.linkeditFileOffset != page ||
        macho.textVmSize != page ||
        readU32le(bytes, text) != lcSegment64 ||
        readU32le(bytes, text + SegmentCommand64.nsects) != 1 ||
        readU64le(bytes, text + SegmentCommand64.filesize) != page ||
        readU64le(bytes, section + Section64.size) != 0 ||
        readU32le(bytes, section + Section64.offset) != page ||
        readU32le(bytes, macho.linkeditCommand + SegmentCommand64.nsects) !=
            0 ||
        macho.commandsEnd > page ||
        Uint8List.sublistView(
          bytes,
          macho.commandsEnd,
          page,
        ).any((b) => b != 0)) {
      machoFail(path, 'linker stub', 'expected an empty unsigned MH_DYLIB');
    }
    const lcSymtab = 2;
    const lcIdDylib = 0xd;
    var hasIdentity = false;
    var hasSymbols = false;
    var command = macho.linkeditCommand + SegmentCommand64.size;
    while (command < macho.commandsEnd) {
      final type = readU32le(bytes, command);
      final size = readU32le(bytes, command + LoadCommand.cmdsize);
      if (type == lcSegment64) {
        machoFail(path, 'linker stub', 'unexpected additional segment');
      }
      if (type == lcIdDylib) {
        if (hasIdentity || size <= 24) {
          machoFail(path, 'linker stub', 'invalid dylib identity');
        }
        hasIdentity = true;
      }
      if (type == lcSymtab) {
        if (hasSymbols ||
            size != 24 ||
            readU32le(bytes, command + 12) != 0 ||
            readU32le(bytes, command + 16) != bytes.length - 8 ||
            readU32le(bytes, command + 20) != 8) {
          machoFail(path, 'linker stub', 'expected an empty symbol table');
        }
        hasSymbols = true;
      }
      command += size;
    }
    if (!hasIdentity || !hasSymbols) {
      machoFail(path, 'linker stub', 'missing dylib identity or symbol table');
    }
  }

  /// Byte-level signing entry point; returns the signed image.
  Uint8List signBytes({
    required String path,
    required Uint8List bytes,
    required String identifier,
    required String? teamIdentifier,
    required Map<String, Object?> entitlements,
    Map<String, Object?>? derEntitlements,
    Uint8List? infoPlistBytes,
    Uint8List? infoPlistSha256,
    Uint8List? codeResourcesBytes,
    Uint8List? codeResourcesSha256,
    DateTime? signingTime,
  }) {
    final macho = MachOLayout.parse(bytes, path);
    if (_iosFramework && macho.fileType != 0x6) {
      machoFail(path, 'framework', 'expected MH_DYLIB');
    }
    final inputs = _collectInputs(
      macho: macho,
      path: path,
      identifier: identifier,
      teamIdentifier: teamIdentifier,
      entitlements: entitlements,
      derEntitlements: derEntitlements,
      infoPlistBytes: infoPlistBytes,
      infoPlistSha256: infoPlistSha256,
      codeResourcesBytes: codeResourcesBytes,
      codeResourcesSha256: codeResourcesSha256,
      signingTime: signingTime,
    );

    final dataOffset = _signatureDataOffset(macho, bytes, path);
    final commandOffset = macho.signatureCommand ?? macho.commandsEnd;
    final code = _buildCodeImage(
      bytes: bytes,
      macho: macho,
      dataOffset: dataOffset,
      commandOffset: commandOffset,
      path: path,
    );
    _updateSignatureLayout(
      code,
      macho,
      commandOffset,
      dataOffset,
      macho.signatureDataSize,
      path,
    );

    // Pass one only measures: the signature covers __LINKEDIT sizes that are
    // not final until the signature's own length is known.
    final provisional = _buildEmbeddedSignature(code, dataOffset, inputs);
    final reserve = _iosFramework ? _frameworkSignatureReserve : 0;
    final needed = alignUp(
      provisional.length + reserve,
      signatureAlignment,
      path,
      'LC_CODE_SIGNATURE.datasize',
    );
    // An existing signature area is reused whenever it is already big enough,
    // which keeps the file length unchanged.
    final canReuseSignatureArea =
        !_iosFramework &&
        macho.signatureCommand != null &&
        macho.signatureDataSize % signatureAlignment == 0 &&
        macho.signatureDataSize >= needed;
    final dataSize = canReuseSignatureArea ? macho.signatureDataSize : needed;
    final finalLength = checkedAdd(
      dataOffset,
      dataSize,
      uint32Max,
      path,
      'final file length',
    );
    writeU32le(
      code,
      commandOffset + CodeSignatureCommand.dataSize,
      dataSize,
      path,
      'LC_CODE_SIGNATURE.datasize',
    );
    _updateLinkedit(code, macho, finalLength, path);

    // Pass two signs the finalized layout. RSA PKCS#1 v1.5 is deterministic in
    // length, so this must land in the space pass one reserved.
    final signature = _buildEmbeddedSignature(code, dataOffset, inputs);
    final cmsSizeChanged =
        signature.length > dataSize ||
        alignUp(
              signature.length + reserve,
              signatureAlignment,
              path,
              'signature length',
            ) !=
            needed;
    if (cmsSizeChanged) {
      machoFail(path, 'CMS size', 'changed while finalizing the Mach-O layout');
    }
    final output = Uint8List(finalLength)..setRange(0, code.length, code);
    final signatureEnd = dataOffset + signature.length;
    output.setRange(dataOffset, signatureEnd, signature);
    if (_iosFramework && macho.signatureDataSize >= dataSize) {
      output.setRange(signatureEnd, finalLength, bytes, signatureEnd);
    }
    return output;
  }

  /// Validates the caller's arguments and precomputes everything both signing
  /// passes consume.
  SignatureInputs _collectInputs({
    required MachOLayout macho,
    required String path,
    required String identifier,
    required String? teamIdentifier,
    required Map<String, Object?> entitlements,
    required Map<String, Object?>? derEntitlements,
    required Uint8List? infoPlistBytes,
    required Uint8List? infoPlistSha256,
    required Uint8List? codeResourcesBytes,
    required Uint8List? codeResourcesSha256,
    required DateTime? signingTime,
  }) {
    requireSigningString(identifier, 'identifier', path);
    final signingAsset = this.signingAsset;
    if (signingAsset != null) {
      if (teamIdentifier == null) {
        machoFail(path, 'team identifier', 'must not be empty');
      }
      requireSigningString(teamIdentifier, 'team identifier', path);
    }
    final infoHash = _hashSource(
      bytes: infoPlistBytes,
      hash: infoPlistSha256,
      field: 'Info.plist hash source',
      path: path,
    );
    final resourcesHash = _hashSource(
      bytes: codeResourcesBytes,
      hash: codeResourcesSha256,
      field: 'CodeResources hash source',
      path: path,
    );
    // Only main executables carry entitlements; libraries get an empty blob.
    final isExecutable = macho.fileType == mhExecute;
    // Built in this order because it decides which error a caller sees when
    // more than one input is malformed.
    final xmlEntitlements = buildEntitlementsXml(
      isExecutable ? entitlements : const {},
      path,
    );
    final derEntitlementsBlob = isExecutable
        ? buildDerEntitlements(derEntitlements ?? entitlements, path)
        : null;
    // `codesign -s -` writes an empty requirement set: there is no
    // certificate for a designated requirement to anchor to.
    final requirement = signingAsset == null
        ? Uint8List.fromList([
            ...be32(csMagicRequirements),
            ...be32(csSuperBlobHeaderLength),
            ...be32(0),
          ])
        : buildRequirements(
            identifier,
            signingAsset.certificateCommonName,
            path,
          );
    return SignatureInputs(
      execSegmentLimit: macho.textVmSize,
      identifier: identifier,
      teamIdentifier: signingAsset == null ? null : teamIdentifier,
      infoHash: infoHash,
      resourcesHash: resourcesHash,
      requirement: requirement,
      xmlEntitlements: xmlEntitlements,
      derEntitlements: derEntitlementsBlob,
      isExecutable: isExecutable,
      signingTime: signingTime ?? DateTime.now(),
      path: path,
    );
  }

  /// The signature starts where an existing one already does, otherwise at the
  /// next 16-byte boundary past the end of the file.
  static int _signatureDataOffset(
    MachOLayout macho,
    Uint8List bytes,
    String path,
  ) {
    final dataOffset = macho.signatureCommand == null
        ? alignUp(
            bytes.length,
            signatureAlignment,
            path,
            'signature data offset',
          )
        : macho.signatureDataOffset;
    if (dataOffset > uint32Max) {
      machoFail(
        path,
        'signature data offset',
        'exceeds the 32-bit Mach-O field',
      );
    }
    return dataOffset;
  }

  /// Copies the code region, injecting `LC_CODE_SIGNATURE` into the
  /// load-command slack when the input has no signature command yet.
  static Uint8List _buildCodeImage({
    required Uint8List bytes,
    required MachOLayout macho,
    required int dataOffset,
    required int commandOffset,
    required String path,
  }) {
    final code = Uint8List(dataOffset);
    final copyLength = bytes.length < dataOffset ? bytes.length : dataOffset;
    code.setRange(0, copyLength, bytes);
    if (macho.signatureCommand != null) return code;

    if (macho.commandSlack < CodeSignatureCommand.size) {
      machoFail(
        path,
        'load-command slack',
        'needs 16 bytes for LC_CODE_SIGNATURE, found ${macho.commandSlack}',
      );
    }
    // Refuse to overwrite anything the linker may still rely on.
    for (
      var index = commandOffset;
      index < commandOffset + CodeSignatureCommand.size;
      index++
    ) {
      if (code[index] != 0) {
        machoFail(path, 'load-command slack', 'contains non-zero data');
      }
    }
    writeU32le(
      code,
      MachHeader64.ncmds,
      macho.ncmds + 1,
      path,
      'mach_header_64.ncmds',
    );
    writeU32le(
      code,
      MachHeader64.sizeofcmds,
      macho.sizeofcmds + CodeSignatureCommand.size,
      path,
      'mach_header_64.sizeofcmds',
    );
    writeU32le(
      code,
      commandOffset + LoadCommand.cmd,
      lcCodeSignature,
      path,
      'cmd',
    );
    writeU32le(
      code,
      commandOffset + LoadCommand.cmdsize,
      CodeSignatureCommand.size,
      path,
      'cmdsize',
    );
    writeU32le(
      code,
      commandOffset + CodeSignatureCommand.dataOffset,
      dataOffset,
      path,
      'LC_CODE_SIGNATURE.dataoff',
    );
    return code;
  }

  Future<Uint8List> _read(String path) async {
    try {
      return await hostServices.host.fileSystem.file(path).readAsBytes();
    } on Object catch (error) {
      throw AppleError('Could not read Mach-O "$path": $error');
    }
  }

  void _updateSignatureLayout(
    Uint8List code,
    MachOLayout macho,
    int commandOffset,
    int dataOffset,
    int initialDataSize,
    String path,
  ) {
    writeU32le(
      code,
      commandOffset + CodeSignatureCommand.dataOffset,
      dataOffset,
      path,
      'LC_CODE_SIGNATURE.dataoff',
    );
    writeU32le(
      code,
      commandOffset + CodeSignatureCommand.dataSize,
      initialDataSize,
      path,
      'LC_CODE_SIGNATURE.datasize',
    );
    final initialLength = checkedAdd(
      dataOffset,
      initialDataSize,
      uint32Max,
      path,
      'provisional file length',
    );
    _updateLinkedit(code, macho, initialLength, path);
  }

  /// Grows `__LINKEDIT` to cover the signature. `vmsize` is only rounded up
  /// when the file actually grew, so linker output with an unrounded `vmsize`
  /// survives a re-sign that fits in place.
  void _updateLinkedit(
    Uint8List code,
    MachOLayout macho,
    int finalLength,
    String path,
  ) {
    final fileSize = finalLength - macho.linkeditFileOffset;
    if (fileSize < 0) {
      machoFail(path, '__LINKEDIT.filesize', 'would become negative');
    }
    final growth = finalLength - macho.originalLength;
    final vmSize = _iosFramework
        ? alignUp(fileSize, 1 << _frameworkPageLog2, path, '__LINKEDIT.vmsize')
        : growth <= 0
        ? macho.linkeditVmSize
        : alignUp(
            checkedAdd(
              macho.linkeditVmSize,
              growth,
              uint32Max,
              path,
              '__LINKEDIT.vmsize',
            ),
            machoPageSize,
            path,
            '__LINKEDIT.vmsize',
          );
    if (vmSize < fileSize) {
      machoFail(path, '__LINKEDIT.vmsize', 'is smaller than the new filesize');
    }
    writeU64le(
      code,
      macho.linkeditCommand + SegmentCommand64.vmsize,
      vmSize,
      path,
      '__LINKEDIT.vmsize',
    );
    writeU64le(
      code,
      macho.linkeditCommand + SegmentCommand64.filesize,
      fileSize,
      path,
      '__LINKEDIT.filesize',
    );
  }

  /// Assembles the `CS_SuperBlob`: code directory, requirements, entitlements,
  /// and the detached CMS signature over the code directory's hash.
  Uint8List _buildEmbeddedSignature(
    Uint8List code,
    int codeLimit,
    SignatureInputs inputs,
  ) {
    final path = inputs.path;
    final derEntitlements = inputs.derEntitlements;
    final specialSlots = _specialSlots(inputs);
    final execSegmentFlags = _execSegmentFlags(inputs);
    final codeDirectory = buildCodeDirectory(
      code: code,
      codeLimit: codeLimit,
      execSegmentLimit: inputs.execSegmentLimit,
      execSegmentFlags: execSegmentFlags,
      identifier: inputs.identifier,
      teamIdentifier: inputs.teamIdentifier,
      specialSlots: specialSlots,
      path: path,
      pageSizeLog2: _iosFramework ? _frameworkPageLog2 : csPageSizeLog2,
      flags: _isAdHoc ? csAdhocFlag : 0,
    );
    final signingAsset = this.signingAsset;
    final Uint8List cms;
    if (signingAsset == null) {
      cms = Uint8List(0);
    } else {
      try {
        cms = signingAsset.buildDetachedCms(
          codeDirectoryBytes: codeDirectory,
          cdhashBytes: sha256Digest(codeDirectory),
          signingTime: inputs.signingTime,
        );
      } on Object catch (error) {
        machoFail(path, 'CMS signature', '$error');
      }
    }
    return buildSuperblob([
      SignatureSlot(type: csslotCodeDirectory, bytes: codeDirectory),
      SignatureSlot(type: csslotRequirements, bytes: inputs.requirement),
      if (!_iosFramework)
        SignatureSlot(type: csslotEntitlements, bytes: inputs.xmlEntitlements),
      if (derEntitlements != null)
        SignatureSlot(type: csslotDerEntitlements, bytes: derEntitlements),
      SignatureSlot(type: csslotSignature, bytes: _cmsWrapper(cms, path)),
    ], path);
  }

  static Uint8List _cmsWrapper(Uint8List cms, String path) =>
      csBlob(csMagicBlobWrapper, cms, path, 'CMS wrapper');

  /// Special slots run from -7 up to -1 and are written in that order, so the
  /// unused -6 and -4 slots must still be present as all-zero hashes.
  List<Uint8List> _specialSlots(SignatureInputs inputs) {
    final derEntitlements = inputs.derEntitlements;
    return <Uint8List>[
      if (inputs.isExecutable) sha256Digest(derEntitlements!),
      if (inputs.isExecutable) Uint8List(csSha256Length),
      if (!_iosFramework) ...[
        sha256Digest(inputs.xmlEntitlements),
        Uint8List(csSha256Length),
      ],
      inputs.resourcesHash,
      sha256Digest(inputs.requirement),
      inputs.infoHash,
    ];
  }

  static int _execSegmentFlags(SignatureInputs inputs) {
    if (!inputs.isExecutable) return 0;
    final allowsUnsigned = entitlementsAllowUnsigned(inputs.xmlEntitlements);
    return csExecsegMainBinary | (allowsUnsigned ? csExecsegAllowUnsigned : 0);
  }

  /// Accepts either the source bytes or a precomputed digest, never both, and
  /// falls back to an all-zero slot when the bundle has no such file.
  static Uint8List _hashSource({
    required Uint8List? bytes,
    required Uint8List? hash,
    required String field,
    required String path,
  }) {
    if (bytes != null && hash != null) {
      machoFail(path, field, 'provide bytes or a SHA-256 hash, not both');
    }
    if (hash != null) {
      if (hash.length != csSha256Length) {
        machoFail(path, field, 'SHA-256 hash must be 32 bytes');
      }
      return Uint8List.fromList(hash);
    }
    return bytes == null ? Uint8List(csSha256Length) : sha256Digest(bytes);
  }
}
