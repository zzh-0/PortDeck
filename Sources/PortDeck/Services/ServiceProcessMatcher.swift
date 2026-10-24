import Darwin
import Foundation

protocol ServiceProcessMatching: Sendable {
    func matches(service: ManagedService, processID: Int32) -> Bool
}

struct ServiceProcessDescription: Equatable, Sendable {
    let executablePath: String
    /// Includes argv[0], as returned by KERN_PROCARGS2.
    let arguments: [String]
    let workingDirectory: String
}

protocol ServiceProcessInspecting: Sendable {
    func description(processID: Int32) -> ServiceProcessDescription?
}

struct DefaultServiceProcessMatcher: ServiceProcessMatching {
    var inspector: any ServiceProcessInspecting = DarwinServiceProcessInspector()

    func matches(service: ManagedService, processID: Int32) -> Bool {
        guard let process = inspector.description(processID: processID),
              let launch = try? ServiceLaunchResolution.resolve(service) else { return false }
        return Self.matches(service: service, launch: launch, process: process)
    }

    static func matches(service: ManagedService, launch: ResolvedServiceLaunch, process: ServiceProcessDescription) -> Bool {
        guard !process.arguments.isEmpty, process.executablePath.hasPrefix("/"),
              process.workingDirectory.hasPrefix("/") else { return false }
        func canonical(_ path: String) -> String {
            URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
        }
        return canonical(process.workingDirectory) == canonical(launch.workingDirectory.path)
            && canonical(process.executablePath) == canonical(launch.executable.path)
            && Array(process.arguments.dropFirst()) == service.arguments
    }
}

/// Read-only kernel inspection. Callers must also validate PID/start time before
/// offering control; a command match alone is not a durable process identity.
struct DarwinServiceProcessInspector: ServiceProcessInspecting {
    func description(processID: Int32) -> ServiceProcessDescription? {
        guard processID > 1 else { return nil }
        // PROC_PIDPATHINFO_MAXSIZE is a compound C macro that Swift cannot import.
        var executable = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let pathSize = executable.withUnsafeMutableBytes {
            proc_pidpath(processID, $0.baseAddress, UInt32($0.count))
        }
        guard pathSize > 0 else { return nil }
        var vnode = proc_vnodepathinfo()
        let vnodeSize = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(processID, PROC_PIDVNODEPATHINFO, 0, &vnode, vnodeSize) == vnodeSize else { return nil }
        let directory = withUnsafeBytes(of: vnode.pvi_cdir.vip_path) { raw in
            String(bytes: raw.prefix(while: { $0 != 0 }), encoding: .utf8)
        }
        var maximum: Int32 = 0
        var maximumSize = MemoryLayout<Int32>.size
        var maximumMIB: [Int32] = [CTL_KERN, KERN_ARGMAX]
        guard sysctl(&maximumMIB, 2, &maximum, &maximumSize, nil, 0) == 0,
              maximum > 0, maximum <= 16 * 1024 * 1024 else { return nil }
        var buffer = [UInt8](repeating: 0, count: Int(maximum))
        var size = buffer.count
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, processID]
        let result = buffer.withUnsafeMutableBytes { sysctl(&mib, 3, $0.baseAddress, &size, nil, 0) }
        guard result == 0, let directory, let arguments = Self.arguments(from: Data(buffer.prefix(size))) else { return nil }
        return ServiceProcessDescription(executablePath: String(cString: executable), arguments: arguments, workingDirectory: directory)
    }

    static func arguments(from data: Data) -> [String]? {
        let bytes = Array(data)
        guard bytes.count >= MemoryLayout<Int32>.size else { return nil }
        let count = data.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        guard count > 0, count <= bytes.count else { return nil }
        var offset = MemoryLayout<Int32>.size
        // Kernel executable path, followed by alignment padding, then argv.
        guard let pathEnd = bytes[offset...].firstIndex(of: 0), pathEnd > offset else { return nil }
        offset = pathEnd + 1
        while offset < bytes.count, bytes[offset] == 0 { offset += 1 }
        var result: [String] = []
        for _ in 0..<Int(count) {
            guard offset < bytes.count, let end = bytes[offset...].firstIndex(of: 0),
                  let argument = String(bytes: bytes[offset..<end], encoding: .utf8) else { return nil }
            result.append(argument)
            offset = end + 1
        }
        return result
    }
}
