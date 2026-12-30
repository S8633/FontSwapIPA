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

@interface ViewController : UIViewController <WKNavigationDelegate, WKDownloadDelegate>
@property UITextField *linkField;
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
    NSArray *titles = @[@"粘贴链接", @"打开链接选字体", @"一键应用全局字体", @"恢复原字体"];
    for (int i = 0; i < 4; i++) {
        UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
        btn.frame = CGRectMake(16, 170 + i * 56, w - 32, 48);
        [btn setTitle:titles[i] forState:UIControlStateNormal];
        btn.titleLabel.font = [UIFont boldSystemFontOfSize:17];
        btn.backgroundColor = i == 2 ? [UIColor systemOrangeColor] : [UIColor secondarySystemBackgroundColor];
        if (i == 2) [btn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        btn.layer.cornerRadius = 10;
        btn.tag = i;
        [btn addTarget:self action:@selector(tap:) forControlEvents:UIControlEventTouchUpInside];
        [self.view addSubview:btn];
    }
    self.logView = [[UITextView alloc] initWithFrame:CGRectMake(16, 406, w - 32, 220)];
    self.logView.editable = NO;
    self.logView.font = [UIFont systemFontOfSize:13];
    [self.view addSubview:self.logView];
    [self log:@"需先在 Dopamine 中挂载 /System/Library/Fonts"];
    NSString *clip = [UIPasteboard generalPasteboard].string;
    self.linkField.text = [clip hasPrefix:@"http"] ? clip : @"https://gurufonts.lanzouv.com/b0hdvshuh";
}
- (void)tap:(UIButton*)btn {
    if (btn.tag == 0) {
        NSString *clip = [UIPasteboard generalPasteboard].string;
        if (clip.length) { self.linkField.text = clip; [self log:@"已粘贴链接"]; }
        else [self log:@"剪贴板是空的，先复制链接"];
    }
    else if (btn.tag == 1) [self openLink];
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
    WKWebViewConfiguration *cfg = [[WKWebViewConfiguration alloc] init];
    self.webView = [[WKWebView alloc] initWithFrame:self.view.bounds configuration:cfg];
    self.webView.navigationDelegate = self;
    self.webView.customUserAgent = @"Mozilla/5.0 (iPhone; CPU iPhone OS 16_4 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.4 Mobile/15E148 Safari/604.1";
    [self.view addSubview:self.webView];
    [self.view bringSubviewToFront:self.webView];
    UIButton *closeBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    closeBtn.frame = CGRectMake(16, 54, 70, 36);
    closeBtn.backgroundColor = [UIColor systemOrangeColor];
    [closeBtn setTitle:@"关闭" forState:UIControlStateNormal];
    [closeBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    closeBtn.layer.cornerRadius = 8;
    [closeBtn addTarget:self action:@selector(closeWeb) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:closeBtn];
    [self.view bringSubviewToFront:closeBtn];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    [req setValue:@"Mozilla/5.0 (iPhone; CPU iPhone OS 16_4 like Mac OS X) AppleWebKit/605.1.15" forHTTPHeaderField:@"User-Agent"];
    [self.webView loadRequest:req];
    [self log:@"在网页里输密码、点字体包下载"];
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
