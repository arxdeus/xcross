// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'dart:convert';
import 'dart:io';

import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:propertylistserialization/propertylistserialization.dart';
import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/localization/xcstrings_compiler.dart';

import '../support/native_test_file_system.dart';

void main() {
  group('XcstringsCompiler', () {
    test(
      'compiles simple strings, escapes special chars, and applies sourceLanguage fallback',
      () async {
        final tmp = Directory.systemTemp.createTempSync('xcstrings_simple_');
        addTearDown(() => tmp.deleteSync(recursive: true));

        final catalogPath = p.join(tmp.path, 'Localizable.xcstrings');
        final outDir = p.join(tmp.path, 'out');
        File(catalogPath).writeAsStringSync(
          jsonEncode({
            'sourceLanguage': 'en',
            'version': '1.0',
            'strings': {
              '': <String, Object?>{},
              'greeting': {
                'localizations': {
                  'en': {
                    'stringUnit': {
                      'state': 'translated',
                      'value': 'Hello, World!',
                    },
                  },
                  'fr': {
                    'stringUnit': {'state': 'translated', 'value': 'Bonjour !'},
                  },
                },
              },
              'Hello %@': {
                'localizations': {
                  'es': {
                    'stringUnit': {'state': 'translated', 'value': 'Hola %@'},
                  },
                  'de': {
                    'stringUnit': {'state': 'new', 'value': ''},
                  },
                },
              },
              'Auto fallback': <String, Object?>{},
              'New source': {
                'localizations': {
                  'en': {
                    'stringUnit': {'state': 'new', 'value': ''},
                  },
                },
              },
              'escaped_"key"\n\t\r\\': {
                'localizations': {
                  'en': {
                    'stringUnit': {
                      'state': 'translated',
                      'value': 'Line1\n"Quoted"\t\\backslash\rEnd',
                    },
                  },
                },
              },
            },
          }),
        );

        final compiler = XcstringsCompiler(
          fileSystem: const NativeTestFileSystem(),
          paths: p.context,
        );
        final result = await compiler.compileFile(
          xcstringsPath: catalogPath,
          outputDirectory: outDir,
        );

        expect(result.sourceLanguage, 'en');
        expect(result.tableName, 'Localizable');
        expect(result.stringsByLanguage['de'], isNull);

        final enStrings = File(
          p.join(outDir, 'en.lproj', 'Localizable.strings'),
        ).readAsStringSync();
        expect(enStrings, contains('"greeting" = "Hello, World!";'));
        expect(enStrings, contains('"Hello %@" = "Hello %@";'));
        expect(enStrings, contains('"Auto fallback" = "Auto fallback";'));
        expect(enStrings, contains('"New source" = "New source";'));
        expect(
          enStrings,
          contains(
            r'"escaped_\"key\"\n\t\r\\" = "Line1\n\"Quoted\"\t\\backslash\rEnd";',
          ),
        );

        final frStrings = File(
          p.join(outDir, 'fr.lproj', 'Localizable.strings'),
        ).readAsStringSync();
        expect(frStrings, '"greeting" = "Bonjour !";\n');

        final esStrings = File(
          p.join(outDir, 'es.lproj', 'Localizable.strings'),
        ).readAsStringSync();
        expect(esStrings, '"Hello %@" = "Hola %@";\n');
      },
    );

    test(
      'generates XML plist .stringsdict for plural variations and substitutions',
      () async {
        final tmp = Directory.systemTemp.createTempSync('xcstrings_plural_');
        addTearDown(() => tmp.deleteSync(recursive: true));

        final catalogPath = p.join(tmp.path, 'Counts.xcstrings');
        final outDir = p.join(tmp.path, 'bundle');
        File(catalogPath).writeAsStringSync(
          jsonEncode({
            'sourceLanguage': 'en',
            'version': '1.0',
            'strings': {
              'items_count %lld': {
                'localizations': {
                  'en': {
                    'variations': {
                      'plural': {
                        'one': {
                          'stringUnit': {
                            'state': 'translated',
                            'value': '%lld item',
                          },
                        },
                        'other': {
                          'stringUnit': {
                            'state': 'translated',
                            'value': '%lld items',
                          },
                        },
                      },
                    },
                  },
                  'ar': {
                    'variations': {
                      'plural': {
                        'zero': {
                          'stringUnit': {
                            'state': 'translated',
                            'value': 'لا عناصر',
                          },
                        },
                        'one': {
                          'stringUnit': {
                            'state': 'translated',
                            'value': 'عنصر واحد',
                          },
                        },
                        'two': {
                          'stringUnit': {
                            'state': 'translated',
                            'value': 'عنصران',
                          },
                        },
                        'few': {
                          'stringUnit': {
                            'state': 'translated',
                            'value': '%lld عناصر',
                          },
                        },
                        'many': {
                          'stringUnit': {
                            'state': 'translated',
                            'value': '%lld عنصراً',
                          },
                        },
                        'other': {
                          'stringUnit': {
                            'state': 'translated',
                            'value': '%lld عنصر',
                          },
                        },
                      },
                    },
                  },
                },
              },
              '%@ has %lld photos': {
                'localizations': {
                  'en': {
                    'variations': {
                      'plural': {
                        'one': {
                          'stringUnit': {
                            'state': 'translated',
                            'value': r'%1$@ has %2$lld photo',
                          },
                        },
                        'other': {
                          'stringUnit': {
                            'state': 'translated',
                            'value': r'%1$@ has %2$lld photos',
                          },
                        },
                      },
                    },
                  },
                },
              },
              'folder_summary': {
                'localizations': {
                  'en': {
                    'stringUnit': {
                      'state': 'translated',
                      'value': '%#@files@ in %#@folders@',
                    },
                    'substitutions': {
                      'files': {
                        'argNum': 1,
                        'formatSpecifier': 'lld',
                        'variations': {
                          'plural': {
                            'one': {
                              'stringUnit': {
                                'state': 'translated',
                                'value': '%arg file',
                              },
                            },
                            'other': {
                              'stringUnit': {
                                'state': 'translated',
                                'value': '%arg files',
                              },
                            },
                          },
                        },
                      },
                      'folders': {
                        'argNum': 2,
                        'formatSpecifier': 'lld',
                        'variations': {
                          'plural': {
                            'one': {
                              'stringUnit': {
                                'state': 'translated',
                                'value': '%arg folder',
                              },
                            },
                            'other': {
                              'stringUnit': {
                                'state': 'translated',
                                'value': '%arg folders',
                              },
                            },
                          },
                        },
                      },
                    },
                  },
                },
              },
            },
          }),
        );

        final compiler = XcstringsCompiler(
          fileSystem: const NativeTestFileSystem(),
          paths: p.context,
        );
        final result = await compiler.compileFile(
          xcstringsPath: catalogPath,
          outputDirectory: outDir,
        );

        expect(
          result.generatedFiles,
          containsAll([
            p.join(outDir, 'en.lproj', 'Counts.stringsdict'),
            p.join(outDir, 'ar.lproj', 'Counts.stringsdict'),
          ]),
        );

        final enPlistXml = File(
          p.join(outDir, 'en.lproj', 'Counts.stringsdict'),
        ).readAsStringSync();
        final enDict =
            PropertyListSerialization.propertyListWithString(enPlistXml)
                as Map<Object?, Object?>;

        final simple = enDict['items_count %lld']! as Map<Object?, Object?>;
        expect(simple['NSStringLocalizedFormatKey'], '%#@arg1@');
        final simpleRule = simple['arg1']! as Map<Object?, Object?>;
        expect(
          simpleRule['NSStringFormatSpecTypeKey'],
          'NSStringPluralRuleType',
        );
        expect(simpleRule['NSStringFormatValueTypeKey'], 'lld');
        expect(simpleRule['one'], '%lld item');
        expect(simpleRule['other'], '%lld items');

        final positional =
            enDict['%@ has %lld photos']! as Map<Object?, Object?>;
        expect(positional['NSStringLocalizedFormatKey'], r'%2$#@arg1@');

        final summary = enDict['folder_summary']! as Map<Object?, Object?>;
        expect(
          summary['NSStringLocalizedFormatKey'],
          r'%1$#@files@ in %2$#@folders@',
        );
        final filesRule = summary['files']! as Map<Object?, Object?>;
        expect(filesRule['one'], r'%1$lld file');
        final foldersRule = summary['folders']! as Map<Object?, Object?>;
        expect(foldersRule['other'], r'%2$lld folders');

        final arPlistXml = File(
          p.join(outDir, 'ar.lproj', 'Counts.stringsdict'),
        ).readAsStringSync();
        final arDict =
            PropertyListSerialization.propertyListWithString(arPlistXml)
                as Map<Object?, Object?>;
        final arSimple = arDict['items_count %lld']! as Map<Object?, Object?>;
        final arRule = arSimple['arg1']! as Map<Object?, Object?>;
        expect(
          arRule.keys,
          containsAll(['zero', 'one', 'two', 'few', 'many', 'other']),
        );
        expect(arRule['zero'], 'لا عناصر');
      },
    );

    test('compiles catalogs of later 1.x format versions', () {
      for (final version in ['1.1', '1.3']) {
        final output = XcstringsCompiler.render(
          jsonEncode({
            'sourceLanguage': 'en',
            'version': version,
            'strings': {
              'Done': {
                'comment': 'A button that closes the sheet.',
                'isCommentAutoGenerated': true,
                'localizations': {
                  'fr': {
                    'stringUnit': {'state': 'translated', 'value': 'OK'},
                  },
                },
              },
              'xcross': {'shouldTranslate': false},
            },
          }),
          tableName: 'Localizable',
        );
        expect(output.stringsByLanguage['en'], {
          'Done': 'Done',
          'xcross': 'xcross',
        }, reason: version);
        expect(output.stringsByLanguage['fr'], {'Done': 'OK'}, reason: version);
      }
    });

    test('rejects invalid catalogs and path-traversal language codes', () {
      expect(
        () => XcstringsCompiler.render('{"version": "1.0"}', tableName: 'T'),
        throwsFormatException,
      );
      expect(
        () => XcstringsCompiler.render(
          '{"sourceLanguage": "en", "version": "2.0", "strings": {}}',
          tableName: 'T',
        ),
        throwsFormatException,
      );
      expect(
        () => XcstringsCompiler.render(
          jsonEncode({
            'sourceLanguage': 'en',
            'version': '1.0',
            'strings': {
              'a': {
                'localizations': {
                  '../evil': {
                    'stringUnit': {'state': 'translated', 'value': 'x'},
                  },
                },
              },
            },
          }),
          tableName: 'T',
        ),
        throwsFormatException,
      );
    });

    test('P1-8: handles mixed positional argNum == 1 substitutions and empty '
        'format templates with multiple variables', () {
      final output = XcstringsCompiler.render(
        jsonEncode({
          'sourceLanguage': 'en',
          'version': '1.0',
          'strings': {
            'Count %lld %@': {
              'localizations': {
                'en': {
                  'stringUnit': {
                    'state': 'translated',
                    'value': r'Count %#@count@ %2$@',
                  },
                  'substitutions': {
                    'count': {
                      'argNum': 1,
                      'formatSpecifier': 'lld',
                      'variations': {
                        'plural': {
                          'one': {
                            'stringUnit': {
                              'state': 'translated',
                              'value': '%arg item',
                            },
                          },
                          'other': {
                            'stringUnit': {
                              'state': 'translated',
                              'value': '%arg items',
                            },
                          },
                        },
                      },
                    },
                  },
                },
              },
            },
            'Seq %lld %@': {
              'localizations': {
                'en': {
                  'stringUnit': {
                    'state': 'translated',
                    'value': 'Seq %#@count@ %@',
                  },
                  'substitutions': {
                    'count': {
                      'argNum': 1,
                      'formatSpecifier': 'lld',
                      'variations': {
                        'plural': {
                          'one': {
                            'stringUnit': {
                              'state': 'translated',
                              'value': '%arg item',
                            },
                          },
                        },
                      },
                    },
                  },
                },
              },
            },
            'NoTemplate %lld %lld': {
              'localizations': {
                'en': {
                  'substitutions': {
                    'files': {
                      'argNum': 1,
                      'formatSpecifier': 'lld',
                      'variations': {
                        'plural': {
                          'one': {
                            'stringUnit': {
                              'state': 'translated',
                              'value': '%arg file',
                            },
                          },
                          'other': {
                            'stringUnit': {
                              'state': 'translated',
                              'value': '%arg files',
                            },
                          },
                        },
                      },
                    },
                    'folders': {
                      'argNum': 2,
                      'formatSpecifier': 'lld',
                      'variations': {
                        'plural': {
                          'one': {
                            'stringUnit': {
                              'state': 'translated',
                              'value': '%arg folder',
                            },
                          },
                          'other': {
                            'stringUnit': {
                              'state': 'translated',
                              'value': '%arg folders',
                            },
                          },
                        },
                      },
                    },
                  },
                },
              },
            },
          },
        }),
        tableName: 'Localizable',
      );

      final enDict = output.stringsDictsByLanguage['en']!;
      final mixed = enDict['Count %lld %@']! as Map<String, Object?>;
      expect(mixed['NSStringLocalizedFormatKey'], r'Count %1$#@count@ %2$@');
      final mixedCount = mixed['count']! as Map<String, Object?>;
      expect(mixedCount['one'], r'%1$lld item');
      expect(mixedCount['other'], r'%1$lld items');

      final seq = enDict['Seq %lld %@']! as Map<String, Object?>;
      expect(seq['NSStringLocalizedFormatKey'], r'Seq %1$#@count@ %@');
      expect((seq['count']! as Map<String, Object?>)['one'], r'%1$lld item');

      final noTemplate =
          enDict['NoTemplate %lld %lld']! as Map<String, Object?>;
      expect(
        noTemplate['NSStringLocalizedFormatKey'],
        r'%1$#@files@ %2$#@folders@',
      );
      expect(
        (noTemplate['files']! as Map<String, Object?>)['one'],
        r'%1$lld file',
      );
      expect(
        (noTemplate['folders']! as Map<String, Object?>)['other'],
        r'%2$lld folders',
      );
    });

    test(
      'P1-9: compiles variations.device and nested variations.device.<idiom>.variations.plural',
      () {
        final output = XcstringsCompiler.render(
          jsonEncode({
            'sourceLanguage': 'en',
            'version': '1.0',
            'strings': {
              'action_label': {
                'localizations': {
                  'en': {
                    'variations': {
                      'device': {
                        'iphone': {
                          'stringUnit': {'state': 'translated', 'value': 'Tap'},
                        },
                        'mac': {
                          'stringUnit': {
                            'state': 'translated',
                            'value': 'Click',
                          },
                        },
                        'other': {
                          'stringUnit': {
                            'state': 'translated',
                            'value': 'Activate',
                          },
                        },
                      },
                    },
                  },
                },
              },
              'taps %@ %lld': {
                'localizations': {
                  'en': {
                    'variations': {
                      'device': {
                        'iphone': {
                          'variations': {
                            'plural': {
                              'one': {
                                'stringUnit': {
                                  'state': 'translated',
                                  'value': 'Tap %@ %lld time',
                                },
                              },
                              'other': {
                                'stringUnit': {
                                  'state': 'translated',
                                  'value': 'Tap %@ %lld times',
                                },
                              },
                            },
                          },
                        },
                        'mac': {
                          'stringUnit': {
                            'state': 'translated',
                            'value': 'Click %@ (%lld)',
                          },
                        },
                      },
                    },
                  },
                },
              },
            },
          }),
          tableName: 'Localizable',
        );

        expect(output.warnings, isEmpty);
        expect(output.stringsByLanguage['en'], {'action_label': 'Activate'});

        final enDict = output.stringsDictsByLanguage['en']!;
        final actionDict = enDict['action_label']! as Map<String, Object?>;
        expect(actionDict['NSStringDeviceSpecificRuleType'], {
          'iphone': 'Tap',
          'mac': 'Click',
        });

        final tapsDict = enDict['taps %@ %lld']! as Map<String, Object?>;
        final tapsDevice =
            tapsDict['NSStringDeviceSpecificRuleType']! as Map<String, Object?>;
        expect(tapsDevice['mac'], 'Click %@ (%lld)');
        final iphonePlural = tapsDevice['iphone']! as Map<String, Object?>;
        expect(iphonePlural['NSStringLocalizedFormatKey'], r'%2$#@arg1@');
        final iphoneArg = iphonePlural['arg1']! as Map<String, Object?>;
        expect(
          iphoneArg['NSStringFormatSpecTypeKey'],
          'NSStringPluralRuleType',
        );
        expect(iphoneArg['NSStringFormatValueTypeKey'], 'lld');
        expect(iphoneArg['one'], r'Tap %1$@ %2$lld time');
        expect(iphoneArg['other'], r'Tap %1$@ %2$lld times');
      },
    );

    test(
      'P2-14: reindexes sequential specifiers to positional inside positional '
      'multi-arg variations.plural while keeping position-1 sequential',
      () {
        final output = XcstringsCompiler.render(
          jsonEncode({
            'sourceLanguage': 'en',
            'version': '1.0',
            'strings': {
              'User %@ has %lld items': {
                'localizations': {
                  'en': {
                    'variations': {
                      'plural': {
                        'one': {
                          'stringUnit': {
                            'state': 'translated',
                            'value': 'One item for %@',
                          },
                        },
                        'other': {
                          'stringUnit': {
                            'state': 'translated',
                            'value': '100%% for %@ (%lld items)',
                          },
                        },
                      },
                    },
                  },
                },
              },
              '%lld items for %@': {
                'localizations': {
                  'en': {
                    'variations': {
                      'plural': {
                        'one': {
                          'stringUnit': {
                            'state': 'translated',
                            'value': '%lld item for %@',
                          },
                        },
                        'other': {
                          'stringUnit': {
                            'state': 'translated',
                            'value': '%lld items for %@',
                          },
                        },
                      },
                    },
                  },
                },
              },
            },
          }),
          tableName: 'Localizable',
        );

        final enDict = output.stringsDictsByLanguage['en']!;
        final secondArg =
            enDict['User %@ has %lld items']! as Map<String, Object?>;
        expect(secondArg['NSStringLocalizedFormatKey'], r'%2$#@arg1@');
        final secondArgRule = secondArg['arg1']! as Map<String, Object?>;
        expect(secondArgRule['one'], r'One item for %1$@');
        expect(secondArgRule['other'], r'100%% for %1$@ (%2$lld items)');

        final firstArg = enDict['%lld items for %@']! as Map<String, Object?>;
        expect(firstArg['NSStringLocalizedFormatKey'], '%#@arg1@');
        final firstArgRule = firstArg['arg1']! as Map<String, Object?>;
        expect(firstArgRule['one'], '%lld item for %@');
        expect(firstArgRule['other'], '%lld items for %@');
      },
    );
  });
}
