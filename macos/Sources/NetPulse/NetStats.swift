import Foundation
import Darwin

/// Cumulative byte counters of one network interface since boot.
struct NetCounters {
    var rx: UInt64 = 0
    var tx: UInt64 = 0
}

enum NetStats {
    private static let NET_RT_IFLIST2: Int32 = 6
    private static let RTM_IFINFO2: UInt8 = 0x12

    /// Interfaces counted as internet traffic:
    /// en* — Wi-Fi, Ethernet, iPhone USB; pdp_ip* — cellular; ppp* — PPP.
    /// Excluded: awdl* (AirDrop), llw*, bridge*, utun* (VPN over en — avoid double counting).
    static func isRelevant(_ name: String) -> Bool {
        if name.hasPrefix("awdl") || name.hasPrefix("llw") || name.hasPrefix("bridge") {
            return false
        }
        return name.hasPrefix("en") || name.hasPrefix("pdp_ip") || name.hasPrefix("ppp")
    }

    /// Reads 64-bit per-interface counters via sysctl NET_RT_IFLIST2 (same source as Activity Monitor).
    /// Per-interface results let the caller compute clamped deltas even when
    /// interfaces appear/disappear (USB adapters, iPhone tethering) or reset individually.
    static func perInterface() -> [String: NetCounters]? {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var len: size_t = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &len, nil, 0) == 0, len > 0 else {
            return nil
        }
        var buf = [UInt8](repeating: 0, count: len)
        guard sysctl(&mib, UInt32(mib.count), &buf, &len, nil, 0) == 0 else {
            return nil
        }

        var result: [String: NetCounters] = [:]
        var offset = 0
        buf.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            while offset + MemoryLayout<if_msghdr>.size <= len {
                let hdr = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr.self)
                let msglen = Int(hdr.ifm_msglen)
                if msglen <= 0 { break }
                if hdr.ifm_type == RTM_IFINFO2, offset + MemoryLayout<if_msghdr2>.size <= len {
                    let hdr2 = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                    var nameBuf = [CChar](repeating: 0, count: Int(IF_NAMESIZE) + 1)
                    if if_indextoname(UInt32(hdr2.ifm_index), &nameBuf) != nil {
                        let name = String(cString: nameBuf)
                        if isRelevant(name) {
                            var c = result[name] ?? NetCounters()
                            c.rx &+= hdr2.ifm_data.ifi_ibytes
                            c.tx &+= hdr2.ifm_data.ifi_obytes
                            result[name] = c
                        }
                    }
                }
                offset += msglen
            }
        }
        return result
    }
}
