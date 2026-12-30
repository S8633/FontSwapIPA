#import <UIKit/UIKit.h>
#import <WebKit/WebKit.h>
#import <spawn.h>
#import <dlfcn.h>
#import <zlib.h>
#include <sys/wait.h>

extern char **environ;
static int runHelper(NSArray<NSString*> *args) {
    NSString *helper = [[NSBundle mainBundle] pathForResource:@"fontswaphelper" ofType:nil];
    if (!helper) helper = @"/var/jb/usr/libexec/fontswap-helper"; // deb 版 helper 位置
    if (![[NSFileManager defaultManager] fileExistsAtPath:helper]) return -1;
    // persona 私有接口用 dlsym 动态取，避免启动时符号缺失闪退
    typedef int (*setPersonaFn)(posix_spawnattr_t*, uid_t, uint32_t);
    typedef int (*setPersonaUidFn)(posix_spawnattr_t*, uid_t);
    setPersonaFn setPersona = (setPersonaFn)dlsym(RTLD_DEFAULT, "posix_spawnattr_set_persona_np");
    setPersonaUidFn setUid = (setPersonaUidFn)dlsym(RTLD_DEFAULT, "posix_spawnattr_set_persona_uid_np");
    setPersonaUidFn setGid = (setPersonaUidFn)dlsym(RTLD_DEFAULT, "posix_spawnattr_set_persona_gid_np");
    posix_spawnattr_t attr; posix_spawnattr_init(&attr);
    if (setPersona) setPersona(&attr, 99, 1);
    if (setUid) setUid(&attr, 0);
    if (setGid) setGid(&attr, 0);
    NSMutableArray *all = [NSMutableArray arrayWithObject:helper];
    [all addObjectsFromArray:args];
    char **argv = calloc(all.count + 1, sizeof(char*));
    for (NSUInteger i = 0; i < all.count; i++) argv[i] = strdup([all[i] UTF8String]);
    pid_t pid = 0;
    int rc = posix_spawn(&pid, [helper UTF8String], NULL, &attr, argv, environ);
    posix_spawnattr_destroy(&attr);
    if (rc != 0) return -1;
    int status = 0; waitpid(pid, &status, 0);
    return WIFEXITED(status) ? WEXITSTATUS(status) : -1;
}

static NSString *fontsRoot(void) {
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *uuid in [fm contentsOfDirectoryAtPath:@"/private/preboot" error:nil]) {
        NSString *base = [@"/private/preboot" stringByAppendingPathComponent:uuid];
        for (NSString *e in [fm contentsOfDirectoryAtPath:base error:nil]) {
            if ([e hasPrefix:@"dopamine-"]) {
                NSString *cand = [base stringByAppendingPathComponent:
                    [e stringByAppendingPathComponent:@"procursus/mnt/System/Library/Fonts"]];
                if ([fm fileExistsAtPath:cand]) return cand;
            }
        }
    }
    return @"/System/Library/Fonts";
}

// 极简 zip 解压（store + deflate）
static NSArray<NSString*> *unzipFile(NSString *zipPath, NSString *destDir) {
    NSData *data = [NSData dataWithContentsOfFile:zipPath];
    if (!data) return @[];
    const uint8_t *b = data.bytes; NSUInteger len = data.length, off = 0;
    NSMutableArray *out = [NSMutableArray array];
    NSFileManager *fm = [NSFileManager defaultManager];
    while (off + 30 <= len && *(uint32_t*)(b + off) == 0x04034b50) {
        uint16_t method = *(uint16_t*)(b + off + 8);
        uint32_t compSize = *(uint32_t*)(b + off + 18);
        uint32_t rawSize = *(uint32_t*)(b + off + 22);
        uint16_t nameLen = *(uint16_t*)(b + off + 26);
        uint16_t extraLen = *(uint16_t*)(b + off + 28);
        NSString *name = [[NSString alloc] initWithBytes:b + off + 30 length:nameLen encoding:NSUTF8StringEncoding];
        NSUInteger dataOff = off + 30 + nameLen + extraLen;
        off = dataOff + compSize;
        if (!name || [name hasSuffix:@"/"] || [name containsString:@"__MACOSX"]) continue;
        NSString *dst = [destDir stringByAppendingPathComponent:name];
        [fm createDirectoryAtPath:[dst stringByDeletingLastPathComponent]
            withIntermediateDirectories:YES attributes:nil error:nil];
        NSData *raw = nil;
        if (method == 0) {
            raw = [data subdataWithRange:NSMakeRange(dataOff, compSize)];
        } else if (method == 8) {
            NSMutableData *buf = [NSMutableData dataWithLength:rawSize];
            z_stream zs = {0};
            zs.next_in = (Bytef*)(b + dataOff); zs.avail_in = compSize;
            zs.next_out = buf.mutableBytes; zs.avail_out = (uInt)rawSize;
            if (inflateInit2(&zs, -15) == Z_OK) {
                if (inflate(&zs, Z_FINISH) == Z_STREAM_END || zs.total_out == rawSize) raw = buf;
                inflateEnd(&zs);
            }
        }
        if (raw && [raw writeToFile:dst atomically:YES]) [out addObject:dst];
    }
    return out;
}

@interface ViewController : UIViewController <WKNavigationDelegate, WKDownloadDelegate, UIDocumentPickerDelegate>
@property UITextField *linkField;
@property UITextField *pwdField;
@property UITextView *logView;
@property NSString *downloadedZip;
@property WKWebView *webView;
@end

@implementation ViewController
- (void)log:(NSString*)s {
    dispatch_async(dispatch_get_main_queue(), ^{
        self.logView.text = [self.logView.text stringByAppendingFormat:@"%@\n", s];
    });
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor systemBackgroundColor];
    self.title = @"Font一键替换";
    CGFloat w = self.view.bounds.size.width;
    self.linkField = [[UITextField alloc] initWithFrame:CGRectMake(16, 110, w - 32, 44)];
    self.linkField.placeholder = @"粘贴蓝奏云链接或 zip 直链";
    self.linkField.borderStyle = UITextBorderStyleRoundedRect;
    self.linkField.autocapitalizationType = UITextAutocapitalizationTypeNone;
    self.linkField.autocorrectionType = UITextAutocorrectionTypeNo;
    [self.view addSubview:self.linkField];
    self.pwdField = [[UITextField alloc] initWithFrame:CGRectMake(16, 162, w - 32, 40)];
    self.pwdField.placeholder = @"蓝奏云提取密码（没有可空）";
    self.pwdField.borderStyle = UITextBorderStyleRoundedRect;
    self.pwdField.autocapitalizationType = UITextAutocapitalizationTypeNone;
    [self.view addSubview:self.pwdField];
    NSArray *titles = @[@"下载字体包", @"导入字体包 zip", @"一键应用全局字体", @"恢复原字体"];
    for (int i = 0; i < 4; i++) {
        UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
        btn.frame = CGRectMake(16, 214 + i * 52, w - 32, 44);
        [btn setTitle:titles[i] forState:UIControlStateNormal];
        btn.titleLabel.font = [UIFont boldSystemFontOfSize:17];
        btn.backgroundColor = i == 2 ? [UIColor systemOrangeColor] : [UIColor secondarySystemBackgroundColor];
        if (i == 2) [btn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        btn.layer.cornerRadius = 10;
        btn.tag = i;
        [btn addTarget:self action:@selector(tap:) forControlEvents:UIControlEventTouchUpInside];
        [self.view addSubview:btn];
    }
    self.logView = [[UITextView alloc] initWithFrame:CGRectMake(16, 430, w - 32, 180)];
    self.logView.editable = NO;
    self.logView.font = [UIFont systemFontOfSize:13];
    [self.view addSubview:self.logView];
    [self log:@"需先在 Dopamine 中挂载 /System/Library/Fonts"];
    NSString *clip = [UIPasteboard generalPasteboard].string;
    NSString *saved = [NSString stringWithContentsOfFile:@"/var/mobile/Media/FontSwapLink.txt" encoding:NSUTF8StringEncoding error:nil];
    saved = [saved stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    self.linkField.text = saved.length ? saved : ([clip hasPrefix:@"http"] ? clip : @"https://gurufonts.lanzouv.com/b0hdvshuh");
}
- (void)tap:(UIButton*)btn {
    if (btn.tag == 0) [self openLink];
    else if (btn.tag == 1) {
        UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc]
            initWithDocumentTypes:@[@"public.zip-archive", @"public.data"]
            inMode:UIDocumentPickerModeImport];
        picker.delegate = self;
        [self presentViewController:picker animated:YES completion:nil];
    }
    else if (btn.tag == 2) [self apply];
    else [self restore];
}
- (void)openLink {
    NSString *s = [self.linkField.text stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSURL *url = [NSURL URLWithString:s];
    if (!url) { [self log:@"链接不对"]; return; }
    if ([url.pathExtension.lowercaseString isEqualToString:@"zip"]) {
        [self log:@"下载中…"];
        [[[NSURLSession sharedSession] downloadTaskWithURL:url
            completionHandler:^(NSURL *tmp, NSURLResponse *resp, NSError *err) {
            if (err || !tmp) { [self log:@"下载失败"]; return; }
            NSString *dst = [NSTemporaryDirectory() stringByAppendingPathComponent:
                resp.suggestedFilename ?: url.lastPathComponent];
            [[NSFileManager defaultManager] removeItemAtPath:dst error:nil];
            [[NSFileManager defaultManager] moveItemAtPath:tmp.path toPath:dst error:nil];
            self.downloadedZip = dst;
            [self log:[NSString stringWithFormat:@"已下载 %@，点一键应用", dst.lastPathComponent]];
        }] resume];
        return;
    }
    [self log:@"正在解析蓝奏云…"];
    [self lanzouParseFolder:url pwd:self.pwdField.text ?: @""];
}
- (void)closeWeb { [self.webView removeFromSuperview]; self.webView = nil; }
- (void)webView:(WKWebView*)wv didFailNavigation:(WKNavigation*)nav withError:(NSError*)err {
    [self log:[NSString stringWithFormat:@"网页加载失败: %@", err.localizedDescription]];
}
- (void)webView:(WKWebView*)wv didFailProvisionalNavigation:(WKNavigation*)nav withError:(NSError*)err {
    [self log:[NSString stringWithFormat:@"网页加载失败: %@", err.localizedDescription]];
}
- (void)webView:(WKWebView*)wv decidePolicyForNavigationResponse:(WKNavigationResponse*)resp
    decisionHandler:(void (^)(WKNavigationResponsePolicy))handler {
    NSString *name = resp.response.suggestedFilename ?: @"";
    handler(([name.lowercaseString hasSuffix:@".zip"] || !resp.canShowMIMEType)
        ? WKNavigationResponsePolicyDownload : WKNavigationResponsePolicyAllow);
}
- (void)webView:(WKWebView*)wv navigationResponse:(WKNavigationResponse*)resp
    didBecomeDownload:(WKDownload*)download { download.delegate = self; }
- (void)download:(WKDownload*)d decideDestinationUsingResponse:(NSURLResponse*)resp
    suggestedFilename:(NSString*)name completionHandler:(void (^)(NSURL*))handler {
    NSString *dst = [NSTemporaryDirectory() stringByAppendingPathComponent:name];
    [[NSFileManager defaultManager] removeItemAtPath:dst error:nil];
    self.downloadedZip = dst;
    handler([NSURL fileURLWithPath:dst]);
}
- (void)downloadDidFinish:(WKDownload*)d {
    [self.webView removeFromSuperview];
    [self log:[NSString stringWithFormat:@"已下载 %@，点一键应用",
        self.downloadedZip.lastPathComponent]];
}
- (void)documentPicker:(UIDocumentPickerViewController*)c didPickDocumentsAtURLs:(NSArray<NSURL*>*)urls {
    NSURL *u = urls.firstObject; if (!u) return;
    NSString *dst = [NSTemporaryDirectory() stringByAppendingPathComponent:u.lastPathComponent];
    [[NSFileManager defaultManager] removeItemAtPath:dst error:nil];
    [[NSFileManager defaultManager] copyItemAtURL:u toURL:[NSURL fileURLWithPath:dst] error:nil];
    self.downloadedZip = dst;
    [self log:[NSString stringWithFormat:@"已导入 %@，点一键应用", dst.lastPathComponent]];
}
- (NSString*)match:(NSString*)pat in:(NSString*)text {
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:pat options:0 error:nil];
    NSTextCheckingResult *m = [re firstMatchInString:text options:0 range:NSMakeRange(0, text.length)];
    return (m && m.numberOfRanges > 1) ? [text substringWithRange:[m rangeAtIndex:1]] : @"";
}
- (void)lanzouParseFolder:(NSURL*)url pwd:(NSString*)pwd {
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    [req setValue:@"Mozilla/5.0 (iPhone; CPU iPhone OS 16_4 like Mac OS X) AppleWebKit/605.1.15" forHTTPHeaderField:@"User-Agent"];
    [[[NSURLSession sharedSession] dataTaskWithRequest:req completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        if (!d) { [self log:@"蓝奏云页面打开失败"]; return; }
        NSString *html = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] ?: @"";
        NSString *lx = [self match:@"'lx':(\\d+)" in:html];
        NSString *uid = [self match:@"'uid':'([^']+)'" in:html];
        NSString *fid = [self match:@"'fid':(\\d+)" in:html];
        NSString *t = [self match:@"'t':(\\d+)" in:html];
        NSString *k = [self match:@"'k':'([^']+)'" in:html];
        if (!fid.length) { [self log:@"没解析到文件列表，链接或密码可能不对"]; return; }
        NSString *body = [NSString stringWithFormat:@"lx=%@&fid=%@&uid=%@&pg=1&rep=0&t=%@&k=%@&up=1&ls=1&pwd=%@",
            lx, fid, uid, t, k, pwd];
        NSURL *ajax = [NSURL URLWithString:[NSString stringWithFormat:@"%@://%@/filemoreajax.php?file=%@",
            url.scheme, url.host, url.lastPathComponent]];
        NSMutableURLRequest *ar = [NSMutableURLRequest requestWithURL:ajax];
        ar.HTTPMethod = @"POST";
        [ar setValue:@"application/x-www-form-urlencoded" forHTTPHeaderField:@"Content-Type"];
        [ar setValue:url.absoluteString forHTTPHeaderField:@"Referer"];
        ar.HTTPBody = [body dataUsingEncoding:NSUTF8StringEncoding];
        [[[NSURLSession sharedSession] dataTaskWithRequest:ar completionHandler:^(NSData *d2, NSURLResponse *r2, NSError *e2) {
            NSDictionary *json = d2 ? [NSJSONSerialization JSONObjectWithData:d2 options:0 error:nil] : nil;
            NSArray *files = json[@"text"];
            if (![files isKindOfClass:[NSArray class]] || !files.count) {
                [self log:@"文件列表为空，检查提取密码"]; return;
            }
            NSDictionary *f = files.firstObject;
            [self log:[NSString stringWithFormat:@"找到字体包: %@", f[@"name_all"] ?: f[@"name"]]];
            [self lanzouDownloadFile:f[@"id"] host:url.host cookie:@"" pwd:pwd];
        }] resume];
    }] resume];
}
- (void)lanzouDownloadFile:(NSString*)fileId host:(NSString*)host cookie:(NSString*)cookie pwd:(NSString*)pwd {
    NSURL *page = [NSURL URLWithString:[NSString stringWithFormat:@"https://%@/%@", host, fileId]];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:page];
    [req setValue:@"Mozilla/5.0 (iPhone; CPU iPhone OS 16_4 like Mac OS X) AppleWebKit/605.1.15" forHTTPHeaderField:@"User-Agent"];
    [[[NSURLSession sharedSession] dataTaskWithRequest:req completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        NSString *html = d ? [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] : @"";
        NSString *src = [self match:@"src=\"(https?://[^\"]+/fn\\?[^\"]+)\"" in:html];
        if (!src.length) src = [self match:@"(https?://[^'\" ]+/fn\\?[^'\" ]+)" in:html];
        if (!src.length) { [self log:@"没找到下载地址"]; return; }
        NSURL *fn = [NSURL URLWithString:src];
        NSMutableURLRequest *fr = [NSMutableURLRequest requestWithURL:fn];
        [fr setValue:page.absoluteString forHTTPHeaderField:@"Referer"];
        [[[NSURLSession sharedSession] dataTaskWithRequest:fr completionHandler:^(NSData *d2, NSURLResponse *r2, NSError *e2) {
            NSString *h2 = d2 ? [[NSString alloc] initWithData:d2 encoding:NSUTF8StringEncoding] : @"";
            NSString *sign = [self match:@"'sign':'([^']+)'" in:h2];
            NSString *websign = [self match:@"websign = '([^']+)'" in:h2];
            NSString *body = [NSString stringWithFormat:@"action=downprocess&sign=%@&websign=%@&signs=%@&ves=1", sign, websign, sign];
            NSURL *ajax = [NSURL URLWithString:[NSString stringWithFormat:@"https://%@/ajaxm.php", host]];
            NSMutableURLRequest *ar = [NSMutableURLRequest requestWithURL:ajax];
            ar.HTTPMethod = @"POST";
            [ar setValue:@"application/x-www-form-urlencoded" forHTTPHeaderField:@"Content-Type"];
            [ar setValue:fn.absoluteString forHTTPHeaderField:@"Referer"];
            ar.HTTPBody = [body dataUsingEncoding:NSUTF8StringEncoding];
            [[[NSURLSession sharedSession] dataTaskWithRequest:ar completionHandler:^(NSData *d3, NSURLResponse *r3, NSError *e3) {
                NSDictionary *json = d3 ? [NSJSONSerialization JSONObjectWithData:d3 options:0 error:nil] : nil;
                NSString *dom = json[@"dom"]; NSString *u = json[@"url"];
                if (!dom.length || !u.length) { [self log:@"获取直链失败"]; return; }
                NSURL *dl = [NSURL URLWithString:[NSString stringWithFormat:@"%@/file/%@", dom, u]];
                [self log:@"下载字体包中…"];
                [[[NSURLSession sharedSession] downloadTaskWithURL:dl completionHandler:^(NSURL *tmp, NSURLResponse *resp, NSError *err) {
                    if (!tmp) { [self log:@"下载失败"]; return; }
                    NSString *dst = [NSTemporaryDirectory() stringByAppendingPathComponent:@"fontpack.zip"];
                    [[NSFileManager defaultManager] removeItemAtPath:dst error:nil];
                    [[NSFileManager defaultManager] moveItemAtPath:tmp.path toPath:dst error:nil];
                    self.downloadedZip = dst;
                    [self log:@"已下载，点一键应用全局字体"];
                }] resume];
            }] resume];
        }] resume];
    }] resume];
}
- (void)apply {
    if (!self.downloadedZip) { [self log:@"先下载字体包"]; return; }
    [self log:@"解压、备份、覆盖中…"];
    dispatch_async(dispatch_get_global_queue(0, 0), ^{
        NSString *work = [NSTemporaryDirectory() stringByAppendingPathComponent:@"FontSwapWork"];
        NSFileManager *fm = [NSFileManager defaultManager];
        [fm removeItemAtPath:work error:nil];
        [fm createDirectoryAtPath:work withIntermediateDirectories:YES attributes:nil error:nil];
        NSArray *files = unzipFile(self.downloadedZip, work);
        NSString *root = fontsRoot();
        NSString *backup = @"/var/mobile/Media/FontSwapBackup";
        NSArray *subs = @[@"Core", @"CoreAddition", @"CoreUI", @"LanguageSupport"];
        if (![fm fileExistsAtPath:[backup stringByAppendingPathComponent:@".done"]]) {
            for (NSString *sub in subs)
                runHelper(@[@"copydir", [root stringByAppendingPathComponent:sub],
                            [backup stringByAppendingPathComponent:sub]]);
            runHelper(@[@"touch", [backup stringByAppendingPathComponent:@".done"]]);
        }
        int applied = 0;
        for (NSString *file in files) {
            NSString *rel = [file substringFromIndex:work.length + 1];
            NSArray *parts = [rel componentsSeparatedByString:@"/"];
            NSString *dst = nil;
            if (parts.count >= 2 && [subs containsObject:parts[parts.count - 2]]) {
                dst = [[root stringByAppendingPathComponent:parts[parts.count - 2]]
                       stringByAppendingPathComponent:parts.lastObject];
            } else {
                for (NSString *sub in subs) {
                    NSString *cand = [[root stringByAppendingPathComponent:sub]
                                      stringByAppendingPathComponent:file.lastPathComponent];
                    if ([fm fileExistsAtPath:cand]) { dst = cand; break; }
                }
            }
            if (dst && runHelper(@[@"copy", file, dst]) == 0) applied++;
        }
        [self log:[NSString stringWithFormat:@"已替换 %d 个字体文件，重启用户空间…", applied]];
        runHelper(@[@"finish"]);
    });
}
- (void)restore {
    [self log:@"恢复原字体…"];
    dispatch_async(dispatch_get_global_queue(0, 0), ^{
        if (runHelper(@[@"restore", @"/var/mobile/Media/FontSwapBackup", fontsRoot()]) == 0) {
            [self log:@"已恢复，重启用户空间…"];
            runHelper(@[@"finish"]);
        } else [self log:@"恢复失败：没找到备份"];
    });
}
@end

@interface AppDelegate : UIResponder <UIApplicationDelegate>
@property UIWindow *window;
@end
@implementation AppDelegate
- (BOOL)application:(UIApplication*)app didFinishLaunchingWithOptions:(NSDictionary*)opts {
    self.window = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
    ViewController *vc = [[ViewController alloc] init];
    self.window.rootViewController =
        [[UINavigationController alloc] initWithRootViewController:vc];
    [self.window makeKeyAndVisible];
    return YES;
}
@end

int main(int argc, char *argv[]) {
    @autoreleasepool {
        return UIApplicationMain(argc, argv, nil, NSStringFromClass([AppDelegate class]));
    }
}
