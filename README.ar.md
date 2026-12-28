<div align="center">

<a href="https://xcross.sh">
  <picture>
    <source media="(prefers-color-scheme: light)" srcset="https://xcross.sh/readme-hero-light.png">
    <img alt="xcross: نشر تطبيقات iOS دون الحاجة إلى Mac. Flutter، Compose Multiplatform، و Swift / Xcode على جهاز iPhone حقيقي، من Windows أو Linux." src="https://xcross.sh/readme-hero-dark.png" width="100%">
  </picture>
</a>

[![Latest release](https://img.shields.io/github/v/release/arxdeus/xcross?style=flat-square&label=release&color=9dc3f6&labelColor=1b2330)](https://github.com/arxdeus/xcross/releases)
[![Integration Tests](https://img.shields.io/github/actions/workflow/status/arxdeus/xcross/integration.yml?branch=main&style=flat-square&label=tests&labelColor=1b2330)](https://github.com/arxdeus/xcross/actions/workflows/integration.yml)
[![GitHub stars](https://img.shields.io/github/stars/arxdeus/xcross?style=flat-square&label=stars&color=9dc3f6&labelColor=1b2330)](https://github.com/arxdeus/xcross/stargazers)
[![License: AGPL v3](https://img.shields.io/badge/license-AGPL--3.0-9dc3f6?style=flat-square&labelColor=1b2330)](LICENSE)

[الموقع](https://xcross.sh) • [فيديو توضيحي](https://youtu.be/L8xhsSMJ8fU) • [التثبيت](#التثبيت) • [بداية سريعة](#البدء-السريع) • [CI/CD](#cicd) • [التوثيق](#التوثيق) • [الأسئلة الشائعة](#الأسئلة-الشائعة)

</div>

يقوم xcross ببناء تطبيق iOS الخاص بك باستخدام سلاسل أدوات Swift و LLVM الرسمية، ويوقّعه باستخدام Apple ID الخاص بك أو مفتاح API من App Store Connect، ويثبّته على جهاز iPhone حقيقي، ويشغّله، ويمنحك إعادة التحميل الساخن (hot reload)، كل ذلك من جهاز Windows أو Linux (يعمل على macOS أيضاً). يدعم **Flutter**، و **[DartNative](docs/dartnative.md)**، و **Compose Multiplatform**، ومشاريع **Swift / Xcode** (`.xcodeproj`، `.xcworkspace`، و `Package.swift`)، وهو ليس غلافاً حول `flutter build ios` أو `xcodebuild`. راجع [كيف يعمل](docs/how-it-works.md).

| الميزة | التفاصيل |
|---|---|
| **Windows و Linux أصليان** | يعمل على الجهاز المضيف باستخدام سلاسل أدوات Swift و LLVM الرسمية. لا حاجة لآلة افتراضية، ولا WSL، ولا macOS |
| **إعادة التحميل الساخن وإعادة التشغيل** | دورة عمل كاملة لـ `r` / `R` على جهاز iPhone حقيقي (iOS 17+) |
| **جميع أوضاع البناء** | وضع التصحيح (JIT) مع إعادة التحميل الساخن، ووضع التحليل (profile)، ووضع الإصدار (AOT) بصيغتي `.app` / `.ipa` |
| **التوقيع والتثبيت** | Apple ID (تعمل الحسابات المجانية) أو مفتاح API من App Store Connect |
| **TestFlight و App Store** | توقيع للتوزيع و `xcross upload` إلى App Store Connect |
| **USB و Wi-Fi** | التشغيل عبر كابل أو لاسلكياً بعد عملية اقتران لمرة واحدة |
| **Flutter و Compose و Swift** | تطبيقات Flutter مع إضافات أصلية، وتطبيقات Kotlin Multiplatform مع مضيفات Compose أو SwiftUI، وتطبيقات Xcode أصلية (`.xcodeproj`/`.xcworkspace`) أو SwiftPM (`Package.swift`) |
| **تصحيح الأخطاء في بيئات التطوير** | VS Code (F5، نقاط التوقف، DevTools) و بيئات JetBrains عبر DAP |
| **CI/CD** | إجراء GitHub، ومكوّن GitLab، وإضافة fastlane لمُشغّلات Linux و Windows |

## المتطلبات

| العنصر | ملاحظات |
|---|---|
| [Swift](https://www.swift.org/install/) **6.4+** | ثبّته بنفسك أولاً (على macOS، استخدم Swift المرافق لـ Xcode الخاص بك) |
| LLVM (clang 20+، `ld64.lld` 19+)، Python 3 + `pymobiledevice3` | يتم تثبيتها بواسطة `xcross setup` |
| ملف `Xcode.xip` كامل | من [xcodereleases.com](https://xcodereleases.com/). يُستخدم مرة واحدة كمدخل لـ SDK، ولا يُثبّت أو يُشغّل أبداً |
| [Flutter](https://flutter.dev) أو JDK 21+ | لتطبيقات Flutter، أو تطبيقات Compose Multiplatform (غير مطلوب لمشاريع Swift / Xcode) |
| جهاز iPhone فيزيائي على **iOS 17+** | عمليات البناء على المحاكي (Simulator) للبناء فقط |

> [!IMPORTANT]
> يبني `xcross sdk install` حزمة SDK الخاصة بـ Darwin لسلسلة أدوات Swift النشطة في ذلك الوقت. إذا قمت بتبديل Swift لاحقاً (`swiftly use`، أو ترقية توزيع)، شغّل `xcross sdk install` مرة أخرى. اختر إصدار Swift أولاً.

المصفوفة الكاملة، معماريات المضيف، وبرامج تشغيل USB لنظام Windows: [المتطلبات](docs/requirements.md).

## التثبيت

تنزّل برامج التثبيت أحدث إصدار، وتضيف xcross إلى `PATH` الخاص بك، وتطبع أي متطلبات سابقة ناقصة.

**Windows** (PowerShell):

```powershell
irm https://raw.githubusercontent.com/arxdeus/xcross/main/install.ps1 | iex
```

**Linux:**

```sh
curl -fsSL https://raw.githubusercontent.com/arxdeus/xcross/main/install.sh | sh
```

لا يوجد إصدار مُجهّز مسبقاً لـ **macOS**. ابنِ من نسخة مستنسخة (يتطلب Dart):

```sh
git clone https://github.com/arxdeus/xcross && cd xcross && ./install.sh --local
```

**NixOS / Nix:** المستودع هو Flake يحتوي على xcross وسلسلة أدواته. راجع [NixOS](docs/nixos.md).

افتح طرفية جديدة بعد ذلك حتى تطبّق القيمة المحدّثة لـ `PATH`. مواقع التثبيت والخيارات: [التثبيت](docs/installation.md).

### التحقق من الإصدار

يحمل كل أرشيف إصدار [شهادة إثبات منشأ بناء SLSA](https://docs.github.com/actions/security-for-github-actions/using-artifact-attestations) مرتبطة بالإيداع (commit) الذي بُني منه، بالإضافة إلى ملف جانبي `.sha256` وملف `SHA256SUMS.txt`:

```sh
gh attestation verify xcross-linux-x64.tar.gz \
  --repo arxdeus/xcross \
  --signer-workflow arxdeus/xcross/.github/workflows/release.yml \
  --source-digest <commit-sha-from-the-release-notes>
```

### التحديث

```sh
xcross update --check   # is there a newer release?
xcross update           # download, verify, and swap it in
```

تثبيت إصدار على وسم (tag)، أو فرع، أو إيداع محدّد: [التحديثات](docs/updates.md).

## البدء السريع

### 1. إعداد الجهاز (مرة واحدة)

قم بتثبيت Swift 6.4+ أولاً. على Linux، يُعدّ [swiftly](https://www.swift.org/install/linux/) الأسهل:

```sh
curl -O "https://download.swift.org/swiftly/linux/swiftly-$(uname -m).tar.gz"
tar zxf "swiftly-$(uname -m).tar.gz" && ./swiftly init --quiet-shell-followup
. "${SWIFTLY_HOME_DIR:-$HOME/.local/share/swiftly}/env.sh"
swift --version
```

على Windows، يمكن لـ `xcross setup` تثبيت Swift نيابةً عنك، بعد الاستفسار. على macOS، استخدم Swift من Xcode أو Command Line Tools.

ثم ثبّت الأدوات المتبقية:

```sh
xcross setup                                 # LLVM, Python, pymobiledevice3 (asks before each step)
```

يختار `xcross setup` النص البرمجي المناسب لمدير الحزم لديك (winget, Scoop, Chocolatey, apt, dnf, pacman, Homebrew)، ويعرض مصدره و SHA-256، ويسأل قبل تشغيله. استخدم `--manager <name>` لاختيار مدير بعينه و`--yes` لتخطي أسئلة التأكيد. راجع [إعداد المضيف](docs/setup.md).

بعد ذلك، استخرج iOS SDK من `Xcode.xip`. راجع [Darwin SDK](docs/darwin-sdk.md).

> [!WARNING]
> **أنت المسؤول الوحيد عن الامتثال لترخيص SDK الخاص بـ Apple.** تمنع البنود 2.5 و 2.7 من [اتفاقية Xcode و Apple SDKs](https://www.apple.com/legal/sla/docs/xcode.pdf) تثبيت أو استخدام iOS SDK على أجهزة غير تابعة لعلامة Apple التجارية.

```sh
xcross sdk install ~/Downloads/Xcode.xip     # once, takes a while
```

لـ Compose Multiplatform، شغّل أيضاً `xcross compose setup` (يتطلب JDK 21+).

### 2. تسجيل الدخول إلى Apple (مرة واحدة)

```sh
xcross auth --apple-id you@example.com      # password + 2FA once, free account works
# or, for paid teams and CI:
xcross auth --issuer-id <uuid> --key-id <id> --private-key AuthKey.p8
```

> [!WARNING]
> استخدم Apple ID ثانويًا، وليس الأساسي. قد تعتبر Apple عمليات تسجيل الدخول من مضيفات غير Mac نشاطاً غير معتاد وتقوم بقفل الحساب.

أي بيانات اعتماد يجب اختيارها، خوادم anisette عن بُعد، والتوقيع دون اتصال: [المصادقة](docs/authentication.md).

### 3. فحص مشروعك

```sh
cd my_flutter_app
xcross flutter doctor      # or: xcross compose doctor, xcross swift doctor
```

للقراءة فقط. يفحص المشروع، سلسلة الأدوات، SDK، تسجيل الدخول، والأجهزة المتصلة. أصلح أي شيء يظهر باللون الأحمر، ثم أعد التشغيل. راجع [flutter doctor](docs/flutter-doctor.md).

لتطبيق iOS جديد باستخدام SwiftPM، أنشئ الهيكل أولاً باستخدام `xcross swift new MyApp`. تُبنى المشاريع الموجودة بصيغة `.xcodeproj` و `.xcworkspace` مباشرة دون أي إعداد. راجع [تطبيقات Swift و Xcode](docs/swift.md).

### 4. توصيل iPhone

فعّل وضع المطور (Developer Mode) على iPhone، ووصّله بالكمبيوتر، واضغط على **Trust This Computer**، ثم ابدأ النفق (tunnel) مرة واحدة عند كل إعادة اتصال:

```sh
xcross tunnel            # Administrator PowerShell on Windows, sudo on Linux
```

راجع [الأجهزة](docs/devices.md) و [النفق](docs/tunnel.md).

### 5. التشغيل

```sh
xcross flutter run                # build, sign, install, launch, hot reload
xcross compose run --watch        # Compose: press r to rebuild and relaunch
xcross swift run --watch          # Swift / Xcode: press r to rebuild and relaunch
```

| المفتاح | Flutter | Compose / Swift (`--watch`) |
|---|---|---|
| `r` | إعادة تحميل ساخنة | إعادة بناء، إعادة تثبيت، إعادة تشغيل |
| `R` | إعادة تشغيل ساخنة | |
| `q` / `Ctrl-C` | خروج | خروج |

ينزّل البناء الأول مكونات المحرك (engine artifacts) ويُصرّف الإضافات الأصلية (native plugins)، لذا يكون أبطأ من عمليات البناء اللاحقة. عند توصيل عدة أجهزة iPhone، ستحصل على قائمة اختيار، أو مرّر `-u <UDID>`.

عند التشغيل على الجهاز لأول مرة، يسأل xcross عما إذا كنت تريد تسجيل المعرّف الأصلي للحزمة (bundle id) أو معرّفاً يبدأ بـ `XCR-`، ويحفظ الإجابة كـ `bundle_id` في مشروعك. أودِعها (commit) حتى تتفق عمليات CI و IDE. راجع [هوية الحزمة](docs/bundle-identity.md).

### 6. خطوات اختيارية لاحقة

```sh
xcross tunnel --wifi && xcross flutter run --wifi   # go wireless, see docs/wireless.md
xcross ide vscode                                   # or: xcross ide idea
xcross flutter install                              # release build that stays on the phone
xcross flutter build --release --ipa                # unsigned .ipa in build/xcross-ios/
xcross swift build --target-platform simulator      # Swift / Xcode Simulator .app (any host)
```

## عمليات بناء الإصدارات النهائية و TestFlight

```sh
xcross flutter build --release --ipa --export-method app-store --build-number 42
xcross upload build/xcross-ios/Runner.ipa
```

سجّل الدخول باستخدام مفتاح API الخاص بـ App Store Connect للفريق المالك للتطبيق، وأنشئ سجل التطبيق في App Store Connect أولاً. يصدر xcross هوية توزيع Apple منفصلة (أو يستورد هويتك باستخدام `xcross auth --import-distribution identity.pem`) ولا يلغيها أبداً. راجع [التوزيع](docs/distribution.md) و [flutter build](docs/flutter-build.md).

## الإعدادات

يستخدم xcross افتراضيًا ما هو موجود في `PATH`. إعداد اختياري بصيغة YAML يحدد مكان Swift و LLVM و Flutter و SDK:

```yaml
toolchains:
  swift: /opt/swift/usr/bin
  llvm: [/opt/llvm/bin]
roots:
  flutterSdk: /opt/flutter
```

عدّله باستخدام `xcross config`، وتحقّق منه باستخدام `xcross config validate`. يُوضع SDK الخاص بـ Flutter لكل مشروع (FVM، puro) في `xcross_project.yaml` أو تحت `xcross:` في `pubspec.yaml`:

```yaml
roots:
  flutterSdk: .fvm/flutter_sdk
```

انظر إلى [الإعدادات](docs/configuration.md) و[متغيرات البيئة](docs/environment-variables.md).

## CI/CD

تُستخدم [GitHub Action](action.yml) و[مكوّن GitLab CI/CD](ci/gitlab/README.md) و[إضافة fastlane](ci/fastlane/README.md) للبناء والتوقيع على أجهزة Linux و Windows. تثبّت هذه الأدوات إصدارًا موثّقًا من xcross وسلسلة الأدوات (toolchain)، وتخزّن SDK الخاص بـ Darwin مؤقتًا (cache)، وتدخل باستخدام مفتاح API الخاص بـ App Store Connect.

```yaml
- uses: subosito/flutter-action@v2
- id: xcross
  uses: arxdeus/xcross@v2
  with:
    xcode-xip: ${{ secrets.XCODE_XIP_URL }}
    sign: true
    udid: ${{ vars.TEST_DEVICE_UDID }}
    app-store-connect-key-id: ${{ secrets.ASC_KEY_ID }}
    app-store-connect-issuer-id: ${{ secrets.ASC_ISSUER_ID }}
    app-store-connect-private-key: ${{ secrets.ASC_PRIVATE_KEY }}
    signing-state: ${{ secrets.XCROSS_SIGNING_STATE }}
- uses: actions/upload-artifact@v4
  with:
    name: ios
    path: ${{ steps.xcross.outputs.ipa-path }}
```

احفظ هوية التوقيع (signing identity) مرة واحدة حتى لا تُصدر CI شهادة جديدة في كل تشغيل. رفع الملفات إلى TestFlight، و GitLab، و fastlane: [CI/CD](docs/ci.md).

## مرجع الأوامر

| الأمر | الوصف |
|---|---|
| `xcross setup` | تثبيت اعتماديات المضيف (host) عبر مدير الحزم الخاص بك، بعد الاستئذان |
| `xcross sdk install <Xcode.xip>` / `sdk clean` | استخراج أو إزالة SDK الخاص بـ Darwin |
| `xcross auth` / `auth clean` | حفظ بيانات اعتماد Apple ID أو App Store Connect / حذفها مع كل مواد التوقيع |
| `xcross tunnel [--wifi]` | تركيب صورة القرص الخاصة بالمطور (Developer Disk Image) وبدء نفق iOS 17+ عبر USB أو Wi-Fi |
| `xcross flutter doctor` | فحص للقراءة فقط للمشروع، وسلسلة الأدوات، و SDK، وتسجيل الدخول، والأجهزة |
| `xcross inspect <ipa\|app>` | فحص حزمة `.ipa` أو `.app` (التوقيع، والصلاحيات، و Info.plist، والبرامج الثنائية) |
| `xcross inspect project` | فحص إعدادات مشروع iOS، والإشعارات (push)، و Firebase، وإصدار التطبيق (Flutter، SwiftPM، Xcode) |
| `xcross inspect devices [--json] [--watch]` | سرد هواتف iPhone المتصلة أو المراقبة لتغيّرات الاتصال |
| `xcross inspect logs [--app <bundle-id>]` | بث وتصفية سجلات iPhone المباشرة عبر USB |
| `xcross inspect crash list` / `pull` | سرد أو حفظ تقارير الأعطال (crash reports) الخاصة بـ iPhone |
| `xcross dn doctor` | [فحص SDK الخاص بـ DartNative وإعداد iOS](docs/dartnative-doctor.md) مع أو بدون مشروع |
| `xcross dn install` | بناء (بوضع release افتراضيًا)، وتوقيع، وتثبيت تطبيق DartNative دون تشغيله |
| `xcross dn build` / `run` | بناء `.app` أو `.ipa` من DartNative / تشغيله على iPhone (iOS 17+) مع إعادة تحميل ساخن أثناء التصحيح (debug hot reload) |
| `xcross flutter run` | بناء، وتوقيع، وتثبيت، وتشغيل، وإعادة تحميل ساخن |
| `xcross flutter build` | بناء `.app` أو `.ipa` في وضع التصحيح (debug) أو التحليل (profile) أو الإصدار النهائي (release)، غير موقّع أو موقّع |
| `xcross flutter install` | بناء (بوضع release افتراضيًا)، وتوقيع، وتثبيت دون مُصحّح (debugger) |
| `xcross flutter precache` / `clean` | جلب مسبق لمكونات المحرك (engine artifacts) / مسح ذاكرة التخزين المؤقت الخاصة بـ xcross لهذا المشروع |
| `xcross compose setup` / `doctor` | تثبيت أدوات مساعدة Kotlin/Native / فحص مشروع Compose |
| `xcross compose build` / `run [--watch]` | بناء إطار عمل KMP، أو `.app` أو `.ipa` / تشغيله على جهاز |
| `xcross compose install` | بناء (بوضع release افتراضيًا)، وتوقيع، وتثبيت تطبيق Compose دون مُصحّح |
| `xcross swift new <name>` / `doctor` | إنشاء تطبيق SwiftUI SwiftPM / فحص مشروع SwiftPM أو Xcode |
| `xcross swift build` / `run [--watch]` | بناء `.app` أو `.ipa` أصلي من Xcode أو SwiftPM / تشغيله على جهاز |
| `xcross swift install` / `clean` | بناء (بوضع release افتراضيًا)، وتوقيع، وتثبيت / مسح مخرجات بناء Swift |
| `xcross upload <ipa>` | رفع ملف IPA موقّع للتوزيع عبر App Store إلى App Store Connect |
| `xcross ide vscode` / `ide idea` | إعداد تصحيح الأخطاء في بيئة التطوير المتكاملة (IDE) |
| `xcross config` / `config show` / `config validate` | تعديل، أو طباعة، أو التحقق من صحة الإعدادات |
| `xcross cache prune` | إزالة مكونات المحرك التي لم يعد أي SDK من Flutter يستخدمها |
| `xcross update` | التحديث إلى أحدث إصدار موثّق |
| `xcross completion` | طباعة النص البرمجي لإكمال الأوامر في shell |

كل علم (flag) لكل أمر: [مرجع CLI](docs/cli.md)، أو `xcross <command> --help`.

## التوثيق

| الموضوع | الصفحات |
|---|---|
| البدء | [مقدمة](docs/introduction.md) • [المتطلبات](docs/requirements.md) • [التثبيت](docs/installation.md) • [إعداد المضيف](docs/setup.md) • [Darwin SDK](docs/darwin-sdk.md) • [بداية سريعة](docs/quick-start.md) • [NixOS](docs/nixos.md) |
| DartNative | [البدء](docs/dartnative.md) • [Doctor](docs/dartnative-doctor.md) • [البناء](docs/dartnative-build.md) • [التشغيل وإعادة التحميل الساخن](docs/dartnative-run.md) • [التثبيت](docs/dartnative-install.md) |
| Flutter | [flutter run](docs/flutter-run.md) • [إعادة التحميل الساخن](docs/hot-reload.md) • [flutter build](docs/flutter-build.md) • [الإضافات](docs/flutter-plugins.md) • [flutter doctor](docs/flutter-doctor.md) |
| Compose Multiplatform | [نظرة عامة](docs/compose.md) • [كشف المشروع](docs/compose-project.md) • [البناء والتشغيل](docs/compose-run.md) • [مضيفات SwiftUI](docs/compose-swiftui.md) • [Kotlin/Native](docs/kotlin-native.md) |
| Swift و Xcode | [تطبيقات Swift و Xcode](docs/swift.md) • [مشاريع Xcode الأصلية](docs/swift.md#native-xcode-projects) • [تطبيقات SwiftPM](docs/swift.md#swiftpm-apps) • [بناءات المحاكي](docs/swift.md#simulator-builds) |
| الأجهزة | [الأجهزة](docs/devices.md) • [النفق](docs/tunnel.md) • [Wi-Fi](docs/wireless.md) • [التصحيح](docs/debugging.md) • [تكامل IDE](docs/ide-integration.md) |
| التوقيع والحزمة | [المصادقة](docs/authentication.md) • [توقيع الكود](docs/code-signing.md) • [التوزيع](docs/distribution.md) • [هوية الحزمة](docs/bundle-identity.md) • [الصلاحيات](docs/entitlements.md) • [موارد التطبيق](docs/app-resources.md) • [امتدادات التطبيق](docs/app-extensions.md) |
| سلسلة الأدوات | [سلسلة الأدوات الأصلية](docs/native-toolchain.md) • [SwiftPM](docs/swiftpm.md) • [ماكرو Swift](docs/swift-macros.md) |
| مرجع | [CI/CD](docs/ci.md) • [CLI](docs/cli.md) • [الإعدادات](docs/configuration.md) • [متغيرات البيئة](docs/environment-variables.md) • [التخزين المؤقت](docs/caching.md) • [التحديثات](docs/updates.md) • [الأمان](docs/security.md) • [استكشاف الأخطاء](docs/troubleshooting.md) • [الأسئلة الشائعة](docs/faq.md) |
| إعداد المشروع | [المضيفات والأهداف](docs/architecture.md) • [اعتماديات المشروع](docs/packages.md) |
| المساهمون | [البنية](docs/_contributors/architecture.md) • [حزم مساحة العمل](docs/_contributors/packages.md) |

تُنشر أدلة CLI على [xcross.sh/docs](https://xcross.sh/docs).

## الأسئلة الشائعة

<details>
<summary><b>هل أحتاج إلى جهاز Mac أو حساب Apple مدفوع؟</b></summary>

يعمل xcross على Windows و Linux. أنت المسؤول الوحيد عن الامتثال [لترخيص SDK الخاص بـ Apple](https://www.apple.com/legal/sla/docs/xcode.pdf)، الذي يحظر استخدام iOS SDK على أجهزة لا تحمل علامة Apple التجارية.

حساب Apple ID مجاني يكفي للبناء والتوقيع والتشغيل على أجهزتك الخاصة. أما TestFlight، ومتجر App Store، وتسجيل الدخول عبر مفاتيح API فتحتاج إلى برنامج مطوري Apple المدفوع.
</details>

<details>
<summary><b>هل تعمل إضافات Flutter الخاصة بي؟</b></summary>

يمكن لمشاريع ومساحات العمل الخاصة بـ Swift Xcode، ومضيفات Compose SwiftUI، وتطبيقات Flutter على iOS استخدام [CocoaPods](docs/requirements.md#cocoapods). ملف Podfile الخاص بمشروع ما يُطلق `pod install`، والذي يشغّل كود Ruby والخطافات (hooks). ابنِ المشاريع الموثوقة فقط. في غياب `ios/Podfile`، يفضّل Flutter على Windows و Linux استخدام SwiftPM ويمكنه ترجمة [ملفات podspec للإضافات المدعومة](docs/flutter-plugins.md) دون الحاجة إلى Ruby.
</details>

<details>
<summary><b>لماذا يحتاج <code>xcross tunnel</code> إلى صلاحيات Administrator أو root؟</b></summary>

تُظهر iOS 17+ خدمات المطورين فقط عبر نفق مشفّر، وإنشاء واجهة الشبكة الخاصة به يتطلب رفع الصلاحيات. شغّله مرة واحدة عند إعادة توصيل كل جهاز. راجع [Tunnel](docs/tunnel.md).
</details>

<details>
<summary><b>تفشل عمليات البناء مع رسالة "this SDK is not supported by the compiler"</b></summary>

تم تثبيت Darwin SDK لسلسلة أدوات Swift (toolchain) مختلفة. عُد إليها، أو شغّل `xcross sdk install ~/Downloads/Xcode.xip` مرة أخرى. راجع [استكشاف الأخطاء وإصلاحها](docs/troubleshooting.md#toolchain).
</details>

<details>
<summary><b>هل يتم تخزين كلمة مرور Apple ID الخاصة بي؟</b></summary>

لا. يخزّن `xcross auth` فقط جلسة خدمات المطورين الناتجة. راجع [الأمان](docs/security.md).
</details>

إجابات إضافية في [الأسئلة الشائعة](docs/faq.md) و [استكشاف الأخطاء وإصلاحها](docs/troubleshooting.md).

## شكر وتقدير

شكرًا للقائمين على صيانة هذه المشاريع، فقد اقتبس xcross منها الكثير وكيّفه:

- [xtool](https://github.com/xtool-org/xtool) - بديل متعدد المنصات لـ Xcode سبّاق في بناء ونشر تطبيقات iOS باستخدام SwiftPM من Linux و Windows.
- [Provision](https://github.com/Dadoum/Provision) - هندسة عكسية لآلية إثبات هوية الآلة ADI الخاصة بـ Apple وإعداد anisette، وهي الأساس وراء مصادقة Apple ID في xcross.
- [anisette-v3-server](https://github.com/Dadoum/anisette-v3-server) - خادم بيانات anisette الذي يدعم تسجيل الدخول عبر Apple ID دون الحاجة إلى أجهزة Apple.

## الدعم

xcross مجاني ومفتوح المصدر. إذا أغناك عن شراء جهاز Mac، ففكّر في رد الجميل:

- **الإسهام** - نرحب بطلبات السحب (pull requests)، من تصحيح الأخطاء المطبعية إلى الميزات الجديدة.
- **الإبلاغ** - هل وجدت خطأً أو ميزة ناقصة؟ [افتح مشكلة](https://github.com/arxdeus/xcross/issues).
- **التبرع** - ادعم التطوير المستمر:

  [![ko-fi](https://ko-fi.com/img/githubbutton_sm.svg)](https://ko-fi.com/E1E0I3G2D)

## الترخيص

[AGPL-3.0](LICENSE)

Copyright (C) 2026 Artemis Kushner
