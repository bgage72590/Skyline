import Darwin

/// This process's physical footprint: what Activity Monitor shows as "Memory".
/// One reader for Settings › Privacy & energy and for the QA memory hooks' logs.
enum MemoryFootprint {
    /// In bytes. Nil when the kernel doesn't answer.
    static func bytes() -> UInt64? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return kr == KERN_SUCCESS ? UInt64(info.phys_footprint) : nil
    }

    /// In whole MB, as the QA logs print it. -1 when unknown.
    static func megabytes() -> Int {
        bytes().map { Int($0 >> 20) } ?? -1
    }
}
