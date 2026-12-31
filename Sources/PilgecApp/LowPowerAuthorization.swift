import Foundation

enum LowPowerAuthorization {
    static let rulePath = "/etc/sudoers.d/pilgec-lowpowermode"
    private static let command = ["/usr/bin/pmset", "-a", "lowpowermode"]
    typealias Result = (status: Int32, error: String)

    static func rule(for username: String) -> String? {
        // Kısa hesap adı tek bir sudoers kullanıcı adı olmalı. ALL ve takma adlar kabul edilmez.
        guard username.range(of: #"\A[A-Za-z_][A-Za-z0-9_.-]{0,254}\z"#, options: .regularExpression) != nil,
              username.range(of: #"\A[A-Z][A-Z0-9_]*\z"#, options: .regularExpression) == nil,
              !["root", "Defaults", "User_Alias", "Runas_Alias", "Host_Alias", "Cmnd_Alias"].contains(username)
        else { return nil }
        let pmset = command.joined(separator: " ")
        return "\(username) ALL=(root) NOPASSWD: \(pmset) 0, \(pmset) 1"
    }

    static func installScript(enabled: Bool, username: String) -> String? {
        guard let rule = rule(for: username) else { return nil }
        // Geçici dosya yönetici tarafından aynı dizinde oluşturulur. Noktalı adı
        // sudoers.d taramasına girmez. Mevcut veya sembolik hedefin üzerine yazma.
        let shell = """
        set -eu
        umask 077
        dest='\(rulePath)'
        [ -d /etc/sudoers.d ] && [ ! -L /etc/sudoers.d ] || exit 1
        [ ! -e "$dest" ] && [ ! -L "$dest" ] || exit 1
        tmp=$(/usr/bin/mktemp /etc/sudoers.d/.pilgec-lowpowermode.XXXXXXXX)
        trap '/bin/rm -f "$tmp"' EXIT
        /usr/bin/printf '%s\\n' '\(rule)' > "$tmp"
        /usr/sbin/visudo -cf "$tmp"
        /usr/sbin/chown root:wheel "$tmp"
        /bin/chmod 0440 "$tmp"
        /bin/mv -n "$tmp" "$dest"
        [ ! -e "$tmp" ] || exit 1
        \(command.joined(separator: " ")) \(enabled ? 1 : 0)
        """
        let escaped = shell.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
        return """
        try
            do shell script "\(escaped)" with prompt "Pilgeç, \(username) hesabına yalnızca Düşük Güç Modu’nu açıp kapatmak için kalıcı, parolasız yetki verecek." with administrator privileges
        on error number -128
            return ""
        end try
        """
    }

    static func apply(enabled: Bool, username: String,
                      ruleExists: () -> Bool = { FileManager.default.fileExists(atPath: rulePath) },
                      run: (String, [String]) -> Result? = execute) -> Bool {
        guard let result = run("/usr/bin/sudo", ["-n"] + command + [enabled ? "1" : "0"]) else { return false }
        if result.status == 0 { return true }
        // pmset veya sudo yapılandırma hatalarında kurulum penceresi açma.
        let denied = ["a password is required", "not allowed to execute", "not in the sudoers file",
                      "not allowed to run sudo"].contains { result.error.contains($0) }
        guard result.status == 1, denied, !ruleExists(),
              let script = installScript(enabled: enabled, username: username) else { return false }
        return run("/usr/bin/osascript", ["-e", script])?.status == 0
    }

    private static func execute(_ executable: String, _ arguments: [String]) -> Result? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if executable == "/usr/bin/sudo" {
            process.environment = ["LC_ALL": "C", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        }
        let errors = Pipe()
        process.standardError = errors
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        do {
            try process.run()
            let data = errors.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return (process.terminationStatus, String(decoding: data, as: UTF8.self))
        } catch {
            return nil
        }
    }
}
