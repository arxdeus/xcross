// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:meta/meta.dart';

// PDF predefined encodings (ISO 32000-1, Annex D) as space-separated
// glyph names. A dot marks an unassigned code. The name-to-Unicode
// mapping is the Adobe Glyph List for New Fonts (AGLFN).

@internal
final pdfEncodingNames = <String, List<String>>{
  'StandardEncoding':
      '. . . . . . . . . . . . . . . . . . . . . . . . . . . . . . . . '
              'space exclam quotedbl numbersign dollar percent ampersand '
              'quoteright parenleft parenright asterisk plus comma hyphen period '
              'slash zero one two three four five six seven eight nine colon '
              'semicolon less equal greater question at A B C D E F G H I J K L M '
              'N O P Q R S T U V W X Y Z bracketleft backslash bracketright '
              'asciicircum underscore quoteleft a b c d e f g h i j k l m n o p q '
              'r s t u v w x y z braceleft bar braceright asciitilde . . . . . . . '
              '. . . . . . . . . . . . . . . . . . . . . . . . . . . exclamdown '
              'cent sterling fraction yen florin section currency quotesingle '
              'quotedblleft guillemotleft guilsinglleft guilsinglright fi fl . '
              'endash dagger daggerdbl periodcentered . paragraph bullet '
              'quotesinglbase quotedblbase quotedblright guillemotright ellipsis '
              'perthousand . questiondown . grave acute circumflex tilde macron '
              'breve dotaccent dieresis . ring cedilla . hungarumlaut ogonek caron '
              'emdash . . . . . . . . . . . . . . . . AE . ordfeminine . . . . '
              'Lslash Oslash OE ordmasculine . . . . . ae . . . dotlessi . . '
              'lslash oslash oe germandbls . . . .'
          .split(' '),
  'WinAnsiEncoding':
      '. . . . . . . . . . . . . . . . . . . . . . . . . . . . . . . . '
              'space exclam quotedbl numbersign dollar percent ampersand '
              'quotesingle parenleft parenright asterisk plus comma hyphen period '
              'slash zero one two three four five six seven eight nine colon '
              'semicolon less equal greater question at A B C D E F G H I J K L M '
              'N O P Q R S T U V W X Y Z bracketleft backslash bracketright '
              'asciicircum underscore grave a b c d e f g h i j k l m n o p q r s '
              't u v w x y z braceleft bar braceright asciitilde bullet Euro '
              'bullet quotesinglbase florin quotedblbase ellipsis dagger daggerdbl '
              'circumflex perthousand Scaron guilsinglleft OE bullet Zcaron bullet '
              'bullet quoteleft quoteright quotedblleft quotedblright bullet '
              'endash emdash tilde trademark scaron guilsinglright oe bullet '
              'zcaron Ydieresis space exclamdown cent sterling currency yen '
              'brokenbar section dieresis copyright ordfeminine guillemotleft '
              'logicalnot hyphen registered macron degree plusminus twosuperior '
              'threesuperior acute mu paragraph periodcentered cedilla onesuperior '
              'ordmasculine guillemotright onequarter onehalf threequarters '
              'questiondown Agrave Aacute Acircumflex Atilde Adieresis Aring AE '
              'Ccedilla Egrave Eacute Ecircumflex Edieresis Igrave Iacute '
              'Icircumflex Idieresis Eth Ntilde Ograve Oacute Ocircumflex Otilde '
              'Odieresis multiply Oslash Ugrave Uacute Ucircumflex Udieresis '
              'Yacute Thorn germandbls agrave aacute acircumflex atilde adieresis '
              'aring ae ccedilla egrave eacute ecircumflex edieresis igrave iacute '
              'icircumflex idieresis eth ntilde ograve oacute ocircumflex otilde '
              'odieresis divide oslash ugrave uacute ucircumflex udieresis yacute '
              'thorn ydieresis'
          .split(' '),
  'MacRomanEncoding':
      '. . . . . . . . . . . . . . . . . . . . . . . . . . . . . . . . '
              'space exclam quotedbl numbersign dollar percent ampersand '
              'quotesingle parenleft parenright asterisk plus comma hyphen period '
              'slash zero one two three four five six seven eight nine colon '
              'semicolon less equal greater question at A B C D E F G H I J K L M '
              'N O P Q R S T U V W X Y Z bracketleft backslash bracketright '
              'asciicircum underscore grave a b c d e f g h i j k l m n o p q r s '
              't u v w x y z braceleft bar braceright asciitilde . Adieresis Aring '
              'Ccedilla Eacute Ntilde Odieresis Udieresis aacute agrave '
              'acircumflex adieresis atilde aring ccedilla eacute egrave '
              'ecircumflex edieresis iacute igrave icircumflex idieresis ntilde '
              'oacute ograve ocircumflex odieresis otilde uacute ugrave '
              'ucircumflex udieresis dagger degree cent sterling section bullet '
              'paragraph germandbls registered copyright trademark acute dieresis '
              '. AE Oslash . plusminus . . yen mu . . . . . ordfeminine '
              'ordmasculine . ae oslash questiondown exclamdown logicalnot . '
              'florin . . guillemotleft guillemotright ellipsis space Agrave '
              'Atilde Otilde OE oe endash emdash quotedblleft quotedblright '
              'quoteleft quoteright divide . ydieresis Ydieresis fraction currency '
              'guilsinglleft guilsinglright fi fl daggerdbl periodcentered '
              'quotesinglbase quotedblbase perthousand Acircumflex Ecircumflex '
              'Aacute Edieresis Egrave Iacute Icircumflex Idieresis Igrave Oacute '
              'Ocircumflex . Ograve Uacute Ucircumflex Ugrave dotlessi circumflex '
              'tilde macron breve dotaccent ring cedilla hungarumlaut ogonek caron'
          .split(' '),
  'SymbolEncoding':
      '. . . . . . . . . . . . . . . . . . . . . . . . . . . . . . . . '
              'space exclam universal numbersign existential percent ampersand '
              'suchthat parenleft parenright asteriskmath plus comma minus period '
              'slash zero one two three four five six seven eight nine colon '
              'semicolon less equal greater question congruent Alpha Beta Chi '
              'Delta Epsilon Phi Gamma Eta Iota theta1 Kappa Lambda Mu Nu Omicron '
              'Pi Theta Rho Sigma Tau Upsilon sigma1 Omega Xi Psi Zeta bracketleft '
              'therefore bracketright perpendicular underscore radicalex alpha '
              'beta chi delta epsilon phi gamma eta iota phi1 kappa lambda mu nu '
              'omicron pi theta rho sigma tau upsilon omega1 omega xi psi zeta '
              'braceleft bar braceright similar . . . . . . . . . . . . . . . . . '
              '. . . . . . . . . . . . . . . . Euro Upsilon1 minute lessequal '
              'fraction infinity florin club diamond heart spade arrowboth '
              'arrowleft arrowup arrowright arrowdown degree plusminus second '
              'greaterequal multiply proportional partialdiff bullet divide '
              'notequal equivalence approxequal ellipsis arrowvertex arrowhorizex '
              'carriagereturn aleph Ifraktur Rfraktur weierstrass circlemultiply '
              'circleplus emptyset intersection union propersuperset '
              'reflexsuperset notsubset propersubset reflexsubset element '
              'notelement angle gradient registerserif copyrightserif '
              'trademarkserif product radical dotmath logicalnot logicaland '
              'logicalor arrowdblboth arrowdblleft arrowdblup arrowdblright '
              'arrowdbldown lozenge angleleft registersans copyrightsans '
              'trademarksans summation parenlefttp parenleftex parenleftbt '
              'bracketlefttp bracketleftex bracketleftbt bracelefttp braceleftmid '
              'braceleftbt braceex . angleright integral integraltp integralex '
              'integralbt parenrighttp parenrightex parenrightbt bracketrighttp '
              'bracketrightex bracketrightbt bracerighttp bracerightmid '
              'bracerightbt .'
          .split(' '),
  'ZapfDingbatsEncoding':
      '. . . . . . . . . . . . . . . . . . . . . . . . . . . . . . . . '
              'space a1 a2 a202 a3 a4 a5 a119 a118 a117 a11 a12 a13 a14 a15 a16 '
              'a105 a17 a18 a19 a20 a21 a22 a23 a24 a25 a26 a27 a28 a6 a7 a8 a9 '
              'a10 a29 a30 a31 a32 a33 a34 a35 a36 a37 a38 a39 a40 a41 a42 a43 a44 '
              'a45 a46 a47 a48 a49 a50 a51 a52 a53 a54 a55 a56 a57 a58 a59 a60 a61 '
              'a62 a63 a64 a65 a66 a67 a68 a69 a70 a71 a72 a73 a74 a203 a75 a204 '
              'a76 a77 a78 a79 a81 a82 a83 a84 a97 a98 a99 a100 . a89 a90 a93 a94 '
              'a91 a92 a205 a85 a206 a86 a87 a88 a95 a96 . . . . . . . . . . . . . '
              '. . . . . . a101 a102 a103 a104 a106 a107 a108 a112 a111 a110 a109 '
              'a120 a121 a122 a123 a124 a125 a126 a127 a128 a129 a130 a131 a132 '
              'a133 a134 a135 a136 a137 a138 a139 a140 a141 a142 a143 a144 a145 '
              'a146 a147 a148 a149 a150 a151 a152 a153 a154 a155 a156 a157 a158 '
              'a159 a160 a161 a163 a164 a196 a165 a192 a166 a167 a168 a169 a170 '
              'a171 a172 a173 a162 a174 a175 a176 a177 a178 a179 a193 a180 a199 '
              'a181 a200 a182 . a201 a183 a184 a197 a185 a194 a198 a186 a195 a187 '
              'a188 a189 a190 a191 .'
          .split(' '),
  'MacExpertEncoding':
      '. . . . . . . . . . . . . . . . . . . . . . . . . . . . . . . . '
              'space exclamsmall Hungarumlautsmall centoldstyle dollaroldstyle '
              'dollarsuperior ampersandsmall Acutesmall parenleftsuperior '
              'parenrightsuperior twodotenleader onedotenleader comma hyphen '
              'period fraction zerooldstyle oneoldstyle twooldstyle threeoldstyle '
              'fouroldstyle fiveoldstyle sixoldstyle sevenoldstyle eightoldstyle '
              'nineoldstyle colon semicolon . threequartersemdash . questionsmall '
              '. . . . Ethsmall . . onequarter onehalf threequarters oneeighth '
              'threeeighths fiveeighths seveneighths onethird twothirds . . . . . '
              '. ff fi fl ffi ffl parenleftinferior . parenrightinferior '
              'Circumflexsmall hypheninferior Gravesmall Asmall Bsmall Csmall '
              'Dsmall Esmall Fsmall Gsmall Hsmall Ismall Jsmall Ksmall Lsmall '
              'Msmall Nsmall Osmall Psmall Qsmall Rsmall Ssmall Tsmall Usmall '
              'Vsmall Wsmall Xsmall Ysmall Zsmall colonmonetary onefitted rupiah '
              'Tildesmall . . asuperior centsuperior . . . . Aacutesmall '
              'Agravesmall Acircumflexsmall Adieresissmall Atildesmall Aringsmall '
              'Ccedillasmall Eacutesmall Egravesmall Ecircumflexsmall '
              'Edieresissmall Iacutesmall Igravesmall Icircumflexsmall '
              'Idieresissmall Ntildesmall Oacutesmall Ogravesmall Ocircumflexsmall '
              'Odieresissmall Otildesmall Uacutesmall Ugravesmall Ucircumflexsmall '
              'Udieresissmall . eightsuperior fourinferior threeinferior '
              'sixinferior eightinferior seveninferior Scaronsmall . centinferior '
              'twoinferior . Dieresissmall . Caronsmall osuperior fiveinferior . '
              'commainferior periodinferior Yacutesmall . dollarinferior . . '
              'Thornsmall . nineinferior zeroinferior Zcaronsmall AEsmall '
              'Oslashsmall questiondownsmall oneinferior Lslashsmall . . . . . . '
              'Cedillasmall . . . . . OEsmall figuredash hyphensuperior . . . . '
              'exclamdownsmall . Ydieresissmall . onesuperior twosuperior '
              'threesuperior foursuperior fivesuperior sixsuperior sevensuperior '
              'ninesuperior zerosuperior . esuperior rsuperior tsuperior . . '
              'isuperior ssuperior dsuperior . . . . . lsuperior Ogoneksmall '
              'Brevesmall Macronsmall bsuperior nsuperior msuperior commasuperior '
              'periodsuperior Dotaccentsmall Ringsmall . . . .'
          .split(' '),
};

@internal
const pdfGlyphUnicode = <String, int>{
  'A': 0x0041,
  'AE': 0x00c6,
  'AEacute': 0x01fc,
  'Aacute': 0x00c1,
  'Abreve': 0x0102,
  'Acircumflex': 0x00c2,
  'Adieresis': 0x00c4,
  'Agrave': 0x00c0,
  'Alpha': 0x0391,
  'Alphatonos': 0x0386,
  'Amacron': 0x0100,
  'Aogonek': 0x0104,
  'Aring': 0x00c5,
  'Aringacute': 0x01fa,
  'Atilde': 0x00c3,
  'B': 0x0042,
  'Beta': 0x0392,
  'C': 0x0043,
  'Cacute': 0x0106,
  'Ccaron': 0x010c,
  'Ccedilla': 0x00c7,
  'Ccircumflex': 0x0108,
  'Cdotaccent': 0x010a,
  'Chi': 0x03a7,
  'D': 0x0044,
  'Dcaron': 0x010e,
  'Dcroat': 0x0110,
  'Delta': 0x2206,
  'E': 0x0045,
  'Eacute': 0x00c9,
  'Ebreve': 0x0114,
  'Ecaron': 0x011a,
  'Ecircumflex': 0x00ca,
  'Edieresis': 0x00cb,
  'Edotaccent': 0x0116,
  'Egrave': 0x00c8,
  'Emacron': 0x0112,
  'Eng': 0x014a,
  'Eogonek': 0x0118,
  'Epsilon': 0x0395,
  'Epsilontonos': 0x0388,
  'Eta': 0x0397,
  'Etatonos': 0x0389,
  'Eth': 0x00d0,
  'Euro': 0x20ac,
  'F': 0x0046,
  'G': 0x0047,
  'Gamma': 0x0393,
  'Gbreve': 0x011e,
  'Gcaron': 0x01e6,
  'Gcircumflex': 0x011c,
  'Gdotaccent': 0x0120,
  'H': 0x0048,
  'H18533': 0x25cf,
  'H18543': 0x25aa,
  'H18551': 0x25ab,
  'H22073': 0x25a1,
  'Hbar': 0x0126,
  'Hcircumflex': 0x0124,
  'I': 0x0049,
  'IJ': 0x0132,
  'Iacute': 0x00cd,
  'Ibreve': 0x012c,
  'Icircumflex': 0x00ce,
  'Idieresis': 0x00cf,
  'Idotaccent': 0x0130,
  'Ifraktur': 0x2111,
  'Igrave': 0x00cc,
  'Imacron': 0x012a,
  'Iogonek': 0x012e,
  'Iota': 0x0399,
  'Iotadieresis': 0x03aa,
  'Iotatonos': 0x038a,
  'Itilde': 0x0128,
  'J': 0x004a,
  'Jcircumflex': 0x0134,
  'K': 0x004b,
  'Kappa': 0x039a,
  'L': 0x004c,
  'Lacute': 0x0139,
  'Lambda': 0x039b,
  'Lcaron': 0x013d,
  'Ldot': 0x013f,
  'Lslash': 0x0141,
  'M': 0x004d,
  'Mu': 0x039c,
  'N': 0x004e,
  'Nacute': 0x0143,
  'Ncaron': 0x0147,
  'Ntilde': 0x00d1,
  'Nu': 0x039d,
  'O': 0x004f,
  'OE': 0x0152,
  'Oacute': 0x00d3,
  'Obreve': 0x014e,
  'Ocircumflex': 0x00d4,
  'Odieresis': 0x00d6,
  'Ograve': 0x00d2,
  'Ohorn': 0x01a0,
  'Ohungarumlaut': 0x0150,
  'Omacron': 0x014c,
  'Omega': 0x2126,
  'Omegatonos': 0x038f,
  'Omicron': 0x039f,
  'Omicrontonos': 0x038c,
  'Oslash': 0x00d8,
  'Oslashacute': 0x01fe,
  'Otilde': 0x00d5,
  'P': 0x0050,
  'Phi': 0x03a6,
  'Pi': 0x03a0,
  'Psi': 0x03a8,
  'Q': 0x0051,
  'R': 0x0052,
  'Racute': 0x0154,
  'Rcaron': 0x0158,
  'Rfraktur': 0x211c,
  'Rho': 0x03a1,
  'S': 0x0053,
  'SF010000': 0x250c,
  'SF020000': 0x2514,
  'SF030000': 0x2510,
  'SF040000': 0x2518,
  'SF050000': 0x253c,
  'SF060000': 0x252c,
  'SF070000': 0x2534,
  'SF080000': 0x251c,
  'SF090000': 0x2524,
  'SF100000': 0x2500,
  'SF110000': 0x2502,
  'SF190000': 0x2561,
  'SF200000': 0x2562,
  'SF210000': 0x2556,
  'SF220000': 0x2555,
  'SF230000': 0x2563,
  'SF240000': 0x2551,
  'SF250000': 0x2557,
  'SF260000': 0x255d,
  'SF270000': 0x255c,
  'SF280000': 0x255b,
  'SF360000': 0x255e,
  'SF370000': 0x255f,
  'SF380000': 0x255a,
  'SF390000': 0x2554,
  'SF400000': 0x2569,
  'SF410000': 0x2566,
  'SF420000': 0x2560,
  'SF430000': 0x2550,
  'SF440000': 0x256c,
  'SF450000': 0x2567,
  'SF460000': 0x2568,
  'SF470000': 0x2564,
  'SF480000': 0x2565,
  'SF490000': 0x2559,
  'SF500000': 0x2558,
  'SF510000': 0x2552,
  'SF520000': 0x2553,
  'SF530000': 0x256b,
  'SF540000': 0x256a,
  'Sacute': 0x015a,
  'Scaron': 0x0160,
  'Scedilla': 0x015e,
  'Scircumflex': 0x015c,
  'Sigma': 0x03a3,
  'T': 0x0054,
  'Tau': 0x03a4,
  'Tbar': 0x0166,
  'Tcaron': 0x0164,
  'Theta': 0x0398,
  'Thorn': 0x00de,
  'U': 0x0055,
  'Uacute': 0x00da,
  'Ubreve': 0x016c,
  'Ucircumflex': 0x00db,
  'Udieresis': 0x00dc,
  'Ugrave': 0x00d9,
  'Uhorn': 0x01af,
  'Uhungarumlaut': 0x0170,
  'Umacron': 0x016a,
  'Uogonek': 0x0172,
  'Upsilon': 0x03a5,
  'Upsilon1': 0x03d2,
  'Upsilondieresis': 0x03ab,
  'Upsilontonos': 0x038e,
  'Uring': 0x016e,
  'Utilde': 0x0168,
  'V': 0x0056,
  'W': 0x0057,
  'Wacute': 0x1e82,
  'Wcircumflex': 0x0174,
  'Wdieresis': 0x1e84,
  'Wgrave': 0x1e80,
  'X': 0x0058,
  'Xi': 0x039e,
  'Y': 0x0059,
  'Yacute': 0x00dd,
  'Ycircumflex': 0x0176,
  'Ydieresis': 0x0178,
  'Ygrave': 0x1ef2,
  'Z': 0x005a,
  'Zacute': 0x0179,
  'Zcaron': 0x017d,
  'Zdotaccent': 0x017b,
  'Zeta': 0x0396,
  'a': 0x0061,
  'aacute': 0x00e1,
  'abreve': 0x0103,
  'acircumflex': 0x00e2,
  'acute': 0x00b4,
  'acutecomb': 0x0301,
  'adieresis': 0x00e4,
  'ae': 0x00e6,
  'aeacute': 0x01fd,
  'agrave': 0x00e0,
  'aleph': 0x2135,
  'alpha': 0x03b1,
  'alphatonos': 0x03ac,
  'amacron': 0x0101,
  'ampersand': 0x0026,
  'angle': 0x2220,
  'angleleft': 0x2329,
  'angleright': 0x232a,
  'anoteleia': 0x0387,
  'aogonek': 0x0105,
  'approxequal': 0x2248,
  'aring': 0x00e5,
  'aringacute': 0x01fb,
  'arrowboth': 0x2194,
  'arrowdblboth': 0x21d4,
  'arrowdbldown': 0x21d3,
  'arrowdblleft': 0x21d0,
  'arrowdblright': 0x21d2,
  'arrowdblup': 0x21d1,
  'arrowdown': 0x2193,
  'arrowleft': 0x2190,
  'arrowright': 0x2192,
  'arrowup': 0x2191,
  'arrowupdn': 0x2195,
  'arrowupdnbse': 0x21a8,
  'asciicircum': 0x005e,
  'asciitilde': 0x007e,
  'asterisk': 0x002a,
  'asteriskmath': 0x2217,
  'at': 0x0040,
  'atilde': 0x00e3,
  'b': 0x0062,
  'backslash': 0x005c,
  'bar': 0x007c,
  'beta': 0x03b2,
  'block': 0x2588,
  'braceleft': 0x007b,
  'braceright': 0x007d,
  'bracketleft': 0x005b,
  'bracketright': 0x005d,
  'breve': 0x02d8,
  'brokenbar': 0x00a6,
  'bullet': 0x2022,
  'c': 0x0063,
  'cacute': 0x0107,
  'caron': 0x02c7,
  'carriagereturn': 0x21b5,
  'ccaron': 0x010d,
  'ccedilla': 0x00e7,
  'ccircumflex': 0x0109,
  'cdotaccent': 0x010b,
  'cedilla': 0x00b8,
  'cent': 0x00a2,
  'chi': 0x03c7,
  'circle': 0x25cb,
  'circlemultiply': 0x2297,
  'circleplus': 0x2295,
  'circumflex': 0x02c6,
  'club': 0x2663,
  'colon': 0x003a,
  'colonmonetary': 0x20a1,
  'comma': 0x002c,
  'congruent': 0x2245,
  'copyright': 0x00a9,
  'currency': 0x00a4,
  'd': 0x0064,
  'dagger': 0x2020,
  'daggerdbl': 0x2021,
  'dcaron': 0x010f,
  'dcroat': 0x0111,
  'degree': 0x00b0,
  'delta': 0x03b4,
  'diamond': 0x2666,
  'dieresis': 0x00a8,
  'dieresistonos': 0x0385,
  'divide': 0x00f7,
  'dkshade': 0x2593,
  'dnblock': 0x2584,
  'dollar': 0x0024,
  'dong': 0x20ab,
  'dotaccent': 0x02d9,
  'dotbelowcomb': 0x0323,
  'dotlessi': 0x0131,
  'dotmath': 0x22c5,
  'e': 0x0065,
  'eacute': 0x00e9,
  'ebreve': 0x0115,
  'ecaron': 0x011b,
  'ecircumflex': 0x00ea,
  'edieresis': 0x00eb,
  'edotaccent': 0x0117,
  'egrave': 0x00e8,
  'eight': 0x0038,
  'element': 0x2208,
  'ellipsis': 0x2026,
  'emacron': 0x0113,
  'emdash': 0x2014,
  'emptyset': 0x2205,
  'endash': 0x2013,
  'eng': 0x014b,
  'eogonek': 0x0119,
  'epsilon': 0x03b5,
  'epsilontonos': 0x03ad,
  'equal': 0x003d,
  'equivalence': 0x2261,
  'estimated': 0x212e,
  'eta': 0x03b7,
  'etatonos': 0x03ae,
  'eth': 0x00f0,
  'exclam': 0x0021,
  'exclamdbl': 0x203c,
  'exclamdown': 0x00a1,
  'existential': 0x2203,
  'f': 0x0066,
  'female': 0x2640,
  'figuredash': 0x2012,
  'filledbox': 0x25a0,
  'filledrect': 0x25ac,
  'five': 0x0035,
  'fiveeighths': 0x215d,
  'florin': 0x0192,
  'four': 0x0034,
  'fraction': 0x2044,
  'franc': 0x20a3,
  'g': 0x0067,
  'gamma': 0x03b3,
  'gbreve': 0x011f,
  'gcaron': 0x01e7,
  'gcircumflex': 0x011d,
  'gdotaccent': 0x0121,
  'germandbls': 0x00df,
  'gradient': 0x2207,
  'grave': 0x0060,
  'gravecomb': 0x0300,
  'greater': 0x003e,
  'greaterequal': 0x2265,
  'guillemotleft': 0x00ab,
  'guillemotright': 0x00bb,
  'guilsinglleft': 0x2039,
  'guilsinglright': 0x203a,
  'h': 0x0068,
  'hbar': 0x0127,
  'hcircumflex': 0x0125,
  'heart': 0x2665,
  'hookabovecomb': 0x0309,
  'house': 0x2302,
  'hungarumlaut': 0x02dd,
  'hyphen': 0x002d,
  'i': 0x0069,
  'iacute': 0x00ed,
  'ibreve': 0x012d,
  'icircumflex': 0x00ee,
  'idieresis': 0x00ef,
  'igrave': 0x00ec,
  'ij': 0x0133,
  'imacron': 0x012b,
  'infinity': 0x221e,
  'integral': 0x222b,
  'integralbt': 0x2321,
  'integraltp': 0x2320,
  'intersection': 0x2229,
  'invbullet': 0x25d8,
  'invcircle': 0x25d9,
  'invsmileface': 0x263b,
  'iogonek': 0x012f,
  'iota': 0x03b9,
  'iotadieresis': 0x03ca,
  'iotadieresistonos': 0x0390,
  'iotatonos': 0x03af,
  'itilde': 0x0129,
  'j': 0x006a,
  'jcircumflex': 0x0135,
  'k': 0x006b,
  'kappa': 0x03ba,
  'kgreenlandic': 0x0138,
  'l': 0x006c,
  'lacute': 0x013a,
  'lambda': 0x03bb,
  'lcaron': 0x013e,
  'ldot': 0x0140,
  'less': 0x003c,
  'lessequal': 0x2264,
  'lfblock': 0x258c,
  'lira': 0x20a4,
  'logicaland': 0x2227,
  'logicalnot': 0x00ac,
  'logicalor': 0x2228,
  'longs': 0x017f,
  'lozenge': 0x25ca,
  'lslash': 0x0142,
  'ltshade': 0x2591,
  'm': 0x006d,
  'macron': 0x00af,
  'male': 0x2642,
  'minus': 0x2212,
  'minute': 0x2032,
  'mu': 0x00b5,
  'multiply': 0x00d7,
  'musicalnote': 0x266a,
  'musicalnotedbl': 0x266b,
  'n': 0x006e,
  'nacute': 0x0144,
  'napostrophe': 0x0149,
  'ncaron': 0x0148,
  'nine': 0x0039,
  'notelement': 0x2209,
  'notequal': 0x2260,
  'notsubset': 0x2284,
  'ntilde': 0x00f1,
  'nu': 0x03bd,
  'numbersign': 0x0023,
  'o': 0x006f,
  'oacute': 0x00f3,
  'obreve': 0x014f,
  'ocircumflex': 0x00f4,
  'odieresis': 0x00f6,
  'oe': 0x0153,
  'ogonek': 0x02db,
  'ograve': 0x00f2,
  'ohorn': 0x01a1,
  'ohungarumlaut': 0x0151,
  'omacron': 0x014d,
  'omega': 0x03c9,
  'omega1': 0x03d6,
  'omegatonos': 0x03ce,
  'omicron': 0x03bf,
  'omicrontonos': 0x03cc,
  'one': 0x0031,
  'onedotenleader': 0x2024,
  'oneeighth': 0x215b,
  'onehalf': 0x00bd,
  'onequarter': 0x00bc,
  'onethird': 0x2153,
  'openbullet': 0x25e6,
  'ordfeminine': 0x00aa,
  'ordmasculine': 0x00ba,
  'orthogonal': 0x221f,
  'oslash': 0x00f8,
  'oslashacute': 0x01ff,
  'otilde': 0x00f5,
  'p': 0x0070,
  'paragraph': 0x00b6,
  'parenleft': 0x0028,
  'parenright': 0x0029,
  'partialdiff': 0x2202,
  'percent': 0x0025,
  'period': 0x002e,
  'periodcentered': 0x00b7,
  'perpendicular': 0x22a5,
  'perthousand': 0x2030,
  'peseta': 0x20a7,
  'phi': 0x03c6,
  'phi1': 0x03d5,
  'pi': 0x03c0,
  'plus': 0x002b,
  'plusminus': 0x00b1,
  'prescription': 0x211e,
  'product': 0x220f,
  'propersubset': 0x2282,
  'propersuperset': 0x2283,
  'proportional': 0x221d,
  'psi': 0x03c8,
  'q': 0x0071,
  'question': 0x003f,
  'questiondown': 0x00bf,
  'quotedbl': 0x0022,
  'quotedblbase': 0x201e,
  'quotedblleft': 0x201c,
  'quotedblright': 0x201d,
  'quoteleft': 0x2018,
  'quotereversed': 0x201b,
  'quoteright': 0x2019,
  'quotesinglbase': 0x201a,
  'quotesingle': 0x0027,
  'r': 0x0072,
  'racute': 0x0155,
  'radical': 0x221a,
  'rcaron': 0x0159,
  'reflexsubset': 0x2286,
  'reflexsuperset': 0x2287,
  'registered': 0x00ae,
  'revlogicalnot': 0x2310,
  'rho': 0x03c1,
  'ring': 0x02da,
  'rtblock': 0x2590,
  's': 0x0073,
  'sacute': 0x015b,
  'scaron': 0x0161,
  'scedilla': 0x015f,
  'scircumflex': 0x015d,
  'second': 0x2033,
  'section': 0x00a7,
  'semicolon': 0x003b,
  'seven': 0x0037,
  'seveneighths': 0x215e,
  'shade': 0x2592,
  'sigma': 0x03c3,
  'sigma1': 0x03c2,
  'similar': 0x223c,
  'six': 0x0036,
  'slash': 0x002f,
  'smileface': 0x263a,
  'space': 0x0020,
  'spade': 0x2660,
  'sterling': 0x00a3,
  'suchthat': 0x220b,
  'summation': 0x2211,
  'sun': 0x263c,
  't': 0x0074,
  'tau': 0x03c4,
  'tbar': 0x0167,
  'tcaron': 0x0165,
  'therefore': 0x2234,
  'theta': 0x03b8,
  'theta1': 0x03d1,
  'thorn': 0x00fe,
  'three': 0x0033,
  'threeeighths': 0x215c,
  'threequarters': 0x00be,
  'tilde': 0x02dc,
  'tildecomb': 0x0303,
  'tonos': 0x0384,
  'trademark': 0x2122,
  'triagdn': 0x25bc,
  'triaglf': 0x25c4,
  'triagrt': 0x25ba,
  'triagup': 0x25b2,
  'two': 0x0032,
  'twodotenleader': 0x2025,
  'twothirds': 0x2154,
  'u': 0x0075,
  'uacute': 0x00fa,
  'ubreve': 0x016d,
  'ucircumflex': 0x00fb,
  'udieresis': 0x00fc,
  'ugrave': 0x00f9,
  'uhorn': 0x01b0,
  'uhungarumlaut': 0x0171,
  'umacron': 0x016b,
  'underscore': 0x005f,
  'underscoredbl': 0x2017,
  'union': 0x222a,
  'universal': 0x2200,
  'uogonek': 0x0173,
  'upblock': 0x2580,
  'upsilon': 0x03c5,
  'upsilondieresis': 0x03cb,
  'upsilondieresistonos': 0x03b0,
  'upsilontonos': 0x03cd,
  'uring': 0x016f,
  'utilde': 0x0169,
  'v': 0x0076,
  'w': 0x0077,
  'wacute': 0x1e83,
  'wcircumflex': 0x0175,
  'wdieresis': 0x1e85,
  'weierstrass': 0x2118,
  'wgrave': 0x1e81,
  'x': 0x0078,
  'xi': 0x03be,
  'y': 0x0079,
  'yacute': 0x00fd,
  'ycircumflex': 0x0177,
  'ydieresis': 0x00ff,
  'yen': 0x00a5,
  'ygrave': 0x1ef3,
  'z': 0x007a,
  'zacute': 0x017a,
  'zcaron': 0x017e,
  'zdotaccent': 0x017c,
  'zero': 0x0030,
  'zeta': 0x03b6,
};
