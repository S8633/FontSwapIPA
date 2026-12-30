import Foundation
import Darwin

// 以 root 身份运行 helper（巨魔 persona 管理）
// 参考 TrollStore Shared/TSUtil.m 的 spawnRoot 实现思路
@_silgen_name("posix_spawnattr_set_persona_np")
private func posix_spawnattr_set_persona_np(
    _ attr: UnsafeMutablePointer<posix_spawnattr_t?>,
    _ personaId: uid_t, _ flags: UInt32) -> Int32

@_silgen_name("posix_spawnattr_set_persona_uid_np")
private func posix_spawnattr_set_persona_uid_np(
    _ attr: UnsafeMutablePointer<posix_spawnattr_t?>,
    _ uid: uid_t) -> Int32

@_silgen_name("posix_spawnattr_set_persona_gid_np")
private func posix_spawnattr_set_persona_gid_np(
    _ attr: UnsafeMutablePointer<posix_spawnattr_t?>,
    _ gid: gid_t) -> Int32

enum SpawnRoot {
    /// 同步运行并返回退出码，失败返回 -1
    static func run(executable: URL, args: [String]) -> Int32 {
        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        // persona 99 + uid/gid 0 = root（需 com.apple.private.persona-mgmt entitlement）
        posix_spawnattr_set_persona_np(&attr, 99, 1)
        posix_spawnattr_set_persona_uid_np(&attr, 0)
        posix_spawnattr_set_persona_gid_np(&attr, 0)

        var argv: [UnsafeMutablePointer<CChar>?] =
            ([executable.path] + args).map { strdup($0) }
        argv.append(nil)
        defer { argv.forEach { free($0) } }

        var pid: pid_t = 0
        let rc = posix_spawn(&pid, executable.path, nil, &attr, argv, environ)
        posix_spawnattr_destroy(&attr)
        guard rc == 0 else { return -1 }

        var status: Int32 = 0
        waitpid(pid, &status, 0)
        // WIFEXITED / WEXITSTATUS
        if (status & 0x7f) == 0 { return (status >> 8) & 0xff }
        return -1
    }
}
