// coreui_verify: loads an Assets.car through Apple's private CoreUI
// framework, renders every image, app icon and color the way UIKit would,
// and compares the result with the source .xcassets catalog.
//
// Build: see run.sh. macOS only. Exit code 0 = everything matched,
// 1 = mismatches/errors, 2 = usage error.
#import <CommonCrypto/CommonDigest.h>
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>
#import <ImageIO/ImageIO.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <objc/message.h>

// Private CoreUI surface, resolved at runtime via NSClassFromString so the
// tool links against CoreUI without class symbol imports.
@interface NSObject (CoreUIPrivate)
- (instancetype)initWithURL:(NSURL *)url error:(NSError **)error;
- (NSArray<NSString *> *)allImageNames;
- (NSArray *)imagesWithName:(NSString *)name;
- (id)imageWithName:(NSString *)name
        scaleFactor:(double)scale
        deviceIdiom:(long long)idiom;
- (id)iconImageWithName:(NSString *)name
            scaleFactor:(double)scale
            deviceIdiom:(long long)idiom
          deviceSubtype:(unsigned long long)subtype
           displayGamut:(long long)gamut
        layoutDirection:(long long)direction
    sizeClassHorizontal:(long long)h
      sizeClassVertical:(long long)v
            desiredSize:(CGSize)size;
- (id)colorWithName:(NSString *)name
       displayGamut:(long long)gamut
        deviceIdiom:(long long)idiom;
- (void)enumerateNamedLookupsUsingBlock:(void (^)(id lookup))block;
- (CGImageRef)image;
- (CGColorRef)cgColor;
- (NSArray *)sizeIndexes;
@end

static double cuiScale(id named) {
  return ((double (*)(id, SEL))objc_msgSend)(named, sel_registerName("scale"));
}

static NSMutableArray<NSDictionary *> *gProblems;
static NSMutableArray<NSDictionary *> *gRenditions;
static NSString *gOutDir;
static double gTolerance = 2;

static void problem(NSString *kind, NSString *asset, NSString *detail) {
  [gProblems addObject:@{@"kind" : kind, @"asset" : asset, @"detail" : detail}];
  fprintf(stderr, "FAIL %-14s %-40s %s\n", kind.UTF8String, asset.UTF8String,
          detail.UTF8String);
}

static long long idiomValue(NSString *idiom) {
  NSDictionary *map = @{
    @"universal" : @0, @"iphone" : @1, @"ipad" : @2, @"tv" : @3,
    @"car" : @4, @"watch" : @5, @"ios-marketing" : @6, @"mac" : @7,
    @"vision" : @8
  };
  NSNumber *n = map[idiom ?: @"universal"];
  return n ? n.longLongValue : 0;
}

/// RGBA8 premultiplied sRGB pixels of [image] (top row first).
static NSData *rgba(CGImageRef image) {
  size_t w = CGImageGetWidth(image), h = CGImageGetHeight(image);
  NSMutableData *data = [NSMutableData dataWithLength:w * h * 4];
  CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  CGContextRef ctx = CGBitmapContextCreate(
      data.mutableBytes, w, h, 8, w * 4, space,
      kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
  CGContextSetBlendMode(ctx, kCGBlendModeCopy);
  CGContextDrawImage(ctx, CGRectMake(0, 0, w, h), image);
  CGContextRelease(ctx);
  CGColorSpaceRelease(space);
  return data;
}

static NSString *sha(NSData *d) {
  unsigned char md[CC_SHA256_DIGEST_LENGTH];
  CC_SHA256(d.bytes, (CC_LONG)d.length, md);
  NSMutableString *s = [NSMutableString string];
  for (int i = 0; i < 8; i++) [s appendFormat:@"%02x", md[i]];
  return s;
}

static void dumpPng(CGImageRef image, NSString *file) {
  if (!gOutDir) return;
  NSURL *url = [NSURL fileURLWithPath:[gOutDir stringByAppendingPathComponent:file]];
  CGImageDestinationRef dst = CGImageDestinationCreateWithURL(
      (__bridge CFURLRef)url, (__bridge CFStringRef)UTTypePNG.identifier, 1, NULL);
  if (!dst) return;
  CGImageDestinationAddImage(dst, image, NULL);
  CGImageDestinationFinalize(dst);
  CFRelease(dst);
}

static CGImageRef loadSource(NSString *path) {
  CGImageSourceRef src = CGImageSourceCreateWithURL(
      (__bridge CFURLRef)[NSURL fileURLWithPath:path], NULL);
  if (!src) return NULL;
  CGImageRef img = CGImageSourceCreateImageAtIndex(src, 0, NULL);
  CFRelease(src);
  return img;
}

/// Compares the CoreUI rendition with the source image pixel by pixel and
/// classifies the difference (size, skew, colors).
static BOOL compare(NSString *label, CGImageRef actual, CGImageRef expected) {
  size_t aw = CGImageGetWidth(actual), ah = CGImageGetHeight(actual);
  size_t ew = CGImageGetWidth(expected), eh = CGImageGetHeight(expected);
  if (aw != ew || ah != eh) {
    problem(@"wrong-size", label,
            [NSString stringWithFormat:@"coreui %zux%zu, source %zux%zu", aw,
                                       ah, ew, eh]);
    return NO;
  }
  NSData *a = rgba(actual), *e = rgba(expected);
  const uint8_t *pa = a.bytes, *pe = e.bytes;
  size_t bad = 0, firstRow = SIZE_MAX, badRows = 0;
  int maxDiff = 0;
  for (size_t y = 0; y < ah; y++) {
    BOOL rowBad = NO;
    for (size_t i = y * aw * 4; i < (y + 1) * aw * 4; i++) {
      int d = abs((int)pa[i] - (int)pe[i]);
      if (d > maxDiff) maxDiff = d;
      if (d > gTolerance) { bad++; rowBad = YES; }
    }
    if (rowBad) { badRows++; if (firstRow == SIZE_MAX) firstRow = y; }
  }
  if (bad == 0) return YES;
  // Skew heuristic: does row y of the rendition match the source at a
  // constant per-row horizontal drift (stride padding misread)?
  NSString *kind = @"wrong-colors";
  if (ah > 2 && firstRow <= 1) {
    for (long shift = 1; shift <= 16; shift++) {
      size_t ok = 0, tested = 0;
      for (size_t y = 1; y < ah; y++) {
        for (size_t x = 0; x + shift * y < aw && x < aw; x += 1) {
          tested++;
          const uint8_t *p1 = pa + (y * aw + x) * 4;
          const uint8_t *p2 = pe + (y * aw + x + shift * y) * 4;
          if (abs(p1[0] - p2[0]) <= gTolerance && abs(p1[3] - p2[3]) <= gTolerance) ok++;
          const uint8_t *q2 = pe + (y * aw + x) * 4;
          const uint8_t *q1 = pa + (y * aw + x + shift * y) * 4;
          if (x + shift * y < aw && abs(q1[0] - q2[0]) <= gTolerance &&
              abs(q1[3] - q2[3]) <= gTolerance) ok++;
        }
      }
      if (tested > 16 && ok * 10 > tested * 9) { kind = @"row-skew"; break; }
    }
  }
  problem(kind, label,
          [NSString stringWithFormat:
                        @"%zu/%zu channels differ (max %d), %zu/%zu rows, first bad row %zu",
                        bad, aw * ah * 4, maxDiff, badRows, ah, firstRow]);
  return NO;
}

static NSDictionary *readJson(NSString *path) {
  NSData *d = [NSData dataWithContentsOfFile:path];
  if (!d) return nil;
  return [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
}

static double parseScale(NSString *s) { return s ? s.doubleValue : 1; }

// A Contents.json color component the way actool reads it: "0x33" is a hex
// byte, "0.2" (any string with a dot) a 0-1 float, "51" or "1" an integer
// byte (so "1" is 1/255). JSON numbers follow the same rule by type.
static double componentValue(id value) {
  if ([value isKindOfClass:[NSNumber class]]) {
    const char *t = [value objCType];
    BOOL isFloat = strcmp(t, @encode(double)) == 0 || strcmp(t, @encode(float)) == 0;
    return isFloat ? [value doubleValue] : [value doubleValue] / 255.0;
  }
  NSString *v = [[value description] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
  if ([v hasPrefix:@"0x"] || [v hasPrefix:@"0X"]) return strtol(v.UTF8String + 2, NULL, 16) / 255.0;
  if ([v containsString:@"."]) return v.doubleValue;
  return v.doubleValue / 255.0;
}

static void checkAssetutil(NSString *car) {
  NSTask *t = [NSTask new];
  t.executableURL = [NSURL fileURLWithPath:@"/usr/bin/assetutil"];
  t.arguments = @[ @"--info", car ];
  NSPipe *out = [NSPipe pipe], *err = [NSPipe pipe];
  t.standardOutput = out;
  t.standardError = err;
  NSError *e;
  if (![t launchAndReturnError:&e]) {
    problem(@"assetutil", car, e.localizedDescription);
    return;
  }
  NSData *o = [out.fileHandleForReading readDataToEndOfFile];
  NSData *ed = [err.fileHandleForReading readDataToEndOfFile];
  [t waitUntilExit];
  NSString *es = [[NSString alloc] initWithData:ed encoding:NSUTF8StringEncoding];
  if (t.terminationStatus != 0)
    problem(@"assetutil", car,
            [NSString stringWithFormat:@"exit %d: %@", t.terminationStatus, es]);
  else if ([es.lowercaseString containsString:@"error"])
    problem(@"assetutil", car, es);
  id json = [NSJSONSerialization JSONObjectWithData:o options:0 error:&e];
  if (![json isKindOfClass:NSArray.class])
    problem(@"assetutil", car, @"output is not a JSON array");
  else
    fprintf(stderr, "assetutil: %lu entries\n", (unsigned long)[json count]);
}

static void recordRendition(NSString *kind, NSString *name, id named,
                            NSString *extra) {
  CGImageRef img = [named image];
  NSMutableDictionary *r = [@{@"kind" : kind, @"name" : name} mutableCopy];
  if (extra) r[@"lookup"] = extra;
  if (!img) {
    r[@"error"] = @"nil CGImage";
    [gRenditions addObject:r];
    return;
  }
  r[@"width"] = @(CGImageGetWidth(img));
  r[@"height"] = @(CGImageGetHeight(img));
  r[@"scale"] = @(cuiScale(named));
  @try { r[@"idiom"] = [named valueForKey:@"idiom"]; } @catch (id _) {}
  @try { r[@"subtype"] = [named valueForKey:@"subtype"]; } @catch (id _) {}
  r[@"sha256_16"] = sha(rgba(img));
  [gRenditions addObject:r];
}

int main(int argc, char **argv) {
  @autoreleasepool {
    NSString *car, *source, *jsonOut;
    for (int i = 1; i < argc; i++) {
      NSString *a = @(argv[i]);
      if ([a isEqual:@"--source"] && i + 1 < argc) source = @(argv[++i]);
      else if ([a isEqual:@"--png-dir"] && i + 1 < argc) gOutDir = @(argv[++i]);
      else if ([a isEqual:@"--json"] && i + 1 < argc) jsonOut = @(argv[++i]);
      else if ([a isEqual:@"--tolerance"] && i + 1 < argc) gTolerance = atof(argv[++i]);
      else if (!car) car = a;
      else { car = nil; break; }
    }
    if (!car) {
      fprintf(stderr,
              "usage: coreui_verify <Assets.car> [--source X.xcassets] "
              "[--png-dir DIR] [--json report.json] [--tolerance N]\n");
      return 2;
    }
    gProblems = [NSMutableArray array];
    gRenditions = [NSMutableArray array];
    if (gOutDir)
      [NSFileManager.defaultManager createDirectoryAtPath:gOutDir
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:nil];
    checkAssetutil(car);

    Class catalogClass = NSClassFromString(@"CUICatalog");
    if (!catalogClass) { fprintf(stderr, "CoreUI unavailable\n"); return 2; }
    NSError *err;
    id catalog = [[catalogClass alloc] initWithURL:[NSURL fileURLWithPath:car]
                                             error:&err];
    if (!catalog) {
      problem(@"load", car, err.description ?: @"CUICatalog returned nil");
    } else {
      // 1. Every named image CoreUI knows about, all variants.
      NSArray *names = [catalog allImageNames];
      fprintf(stderr, "CoreUI image names: %s\n",
              [[names componentsJoinedByString:@", "] UTF8String]);
      for (NSString *name in names) {
        NSArray *variants = [catalog imagesWithName:name];
        if (variants.count == 0 &&
            ![catalog colorWithName:name displayGamut:0 deviceIdiom:1])
          problem(@"missing", name, @"imagesWithName: empty");
        int idx = 0;
        for (id v in variants) {
          if (![v respondsToSelector:@selector(image)]) {
            // CUINamedMultisizeImageSet: the app icon's size table.
            NSMutableArray *sizes = [NSMutableArray array];
            if ([v respondsToSelector:@selector(sizeIndexes)])
              for (id s in [v sizeIndexes]) [sizes addObject:[[s description] stringByReplacingOccurrencesOfString:@"^<[^ ]+ 0x[0-9a-f]+> " withString:@"" options:NSRegularExpressionSearch range:NSMakeRange(0, [[s description] length])]];
            [gRenditions addObject:@{@"kind" : NSStringFromClass([v class]), @"name" : name, @"sizes" : sizes}];
            if (sizes.count == 0) problem(@"multisize", name, @"multisize set has no size indexes");
            continue;
          }
          recordRendition(@"image", name, v, @"imagesWithName:");
          CGImageRef img = [v image];
          if (!img) problem(@"decode", name, @"CUINamedImage.image is nil");
          else dumpPng(img, [NSString stringWithFormat:@"%@-variant%d@%gx.png", name, idx, cuiScale(v)]);
          idx++;
        }
      }
      // 2. Source catalog driven lookups.
      NSFileManager *fm = NSFileManager.defaultManager;
      NSDirectoryEnumerator *en = source ? [fm enumeratorAtPath:source] : nil;
      for (NSString *rel in en) {
        NSString *ext = rel.pathExtension;
        NSString *dir = [source stringByAppendingPathComponent:rel];
        NSString *name = rel.lastPathComponent.stringByDeletingPathExtension;
        NSDictionary *contents = readJson([dir stringByAppendingPathComponent:@"Contents.json"]);
        if ([ext isEqual:@"imageset"]) {
          for (NSDictionary *e in contents[@"images"]) {
            if (!e[@"filename"] || e[@"appearances"]) continue;
            double scale = parseScale(e[@"scale"]);
            long long idiom = idiomValue(e[@"idiom"]);
            NSString *label = [NSString stringWithFormat:@"%@ %@ @%gx", name,
                                                         e[@"idiom"], scale];
            id named = [catalog imageWithName:name scaleFactor:scale deviceIdiom:idiom == 0 ? 1 : idiom];
            CGImageRef src = loadSource([dir stringByAppendingPathComponent:e[@"filename"]]);
            if (!named || ![named image]) { problem(@"missing", label, @"imageWithName:scaleFactor:deviceIdiom: nil"); }
            else if (cuiScale(named) != scale) {
              problem(@"wrong-scale", label, [NSString stringWithFormat:@"got @%gx", cuiScale(named)]);
            } else if (src) {
              dumpPng([named image], [NSString stringWithFormat:@"%@-%@@%gx.png", name, e[@"idiom"], scale]);
              compare(label, [named image], src);
            }
            if (src) CGImageRelease(src);
          }
        } else if ([ext isEqual:@"appiconset"]) {
          for (NSDictionary *e in contents[@"images"]) {
            if (!e[@"filename"]) continue;
            double scale = parseScale(e[@"scale"]);
            NSArray *dims = [e[@"size"] componentsSeparatedByString:@"x"];
            CGSize pt = CGSizeMake([dims[0] doubleValue], [dims[1] doubleValue]);
            NSString *idiomName = e[@"idiom"] ?: @"universal";
            long long idiom = idiomValue(idiomName);
            NSString *label = [NSString stringWithFormat:@"%@ %@ %@@%gx", name, idiomName, e[@"size"], scale];
            CGImageRef src = loadSource([dir stringByAppendingPathComponent:e[@"filename"]]);
            // Single-size "universal" icons are compiled for iPhone (and iPad);
            // springboard looks them up with the device idiom.
            id icon = [catalog iconImageWithName:name scaleFactor:scale deviceIdiom:idiom == 0 ? 1 : idiom
                                   deviceSubtype:0 displayGamut:0 layoutDirection:0
                             sizeClassHorizontal:0 sizeClassVertical:0 desiredSize:pt];
            if (!icon || ![icon image]) {
              problem(@"missing-icon", label, @"iconImageWithName:...desiredSize: nil");
            } else {
              recordRendition(@"icon", name, icon, label);
              dumpPng([icon image], [NSString stringWithFormat:@"%@-%@-%@@%gx.png", name, idiomName, e[@"size"], scale]);
              if (src) compare(label, [icon image], src);
            }
            if (src) CGImageRelease(src);
          }
        } else if ([ext isEqual:@"colorset"]) {
          for (NSDictionary *e in contents[@"colors"]) {
            if (e[@"appearances"]) continue;
            NSDictionary *c = e[@"color"][@"components"];
            long long idiom = idiomValue(e[@"idiom"]);
            id color = [catalog colorWithName:name displayGamut:0 deviceIdiom:idiom == 0 ? 1 : idiom];
            if (!color || ![color cgColor]) { problem(@"missing-color", name, @"colorWithName: nil"); continue; }
            CGColorRef cg = [color cgColor];
            size_t n = CGColorGetNumberOfComponents(cg);
            const CGFloat *comp = CGColorGetComponents(cg);
            NSMutableArray *got = [NSMutableArray array];
            for (size_t i = 0; i < n; i++) [got addObject:@(comp[i])];
            [gRenditions addObject:@{@"kind" : @"color", @"name" : name, @"components" : got}];
            NSArray *keys = c[@"red"] ? @[ @"red", @"green", @"blue", @"alpha" ] : @[ @"white", @"alpha" ];
            if (keys.count != n) { problem(@"wrong-color", name, [NSString stringWithFormat:@"%zu components", n]); continue; }
            for (size_t i = 0; i < n; i++) {
              double want = componentValue(c[keys[i]]);
              if (fabs(want - comp[i]) > 0.01)
                problem(@"wrong-color", name, [NSString stringWithFormat:@"%@ want %.3f got %.3f", keys[i], want, comp[i]]);
            }
          }
        }
      }
    }
    NSDictionary *report = @{@"car" : car, @"renditions" : gRenditions, @"problems" : gProblems};
    NSData *json = [NSJSONSerialization dataWithJSONObject:report
                                                   options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys
                                                     error:nil];
    if (jsonOut) [json writeToFile:jsonOut atomically:YES];
    else fwrite(json.bytes, 1, json.length, stdout);
    fprintf(stderr, "%s: %lu renditions checked, %lu problems\n", car.UTF8String,
            (unsigned long)gRenditions.count, (unsigned long)gProblems.count);
    return gProblems.count ? 1 : 0;
  }
}
