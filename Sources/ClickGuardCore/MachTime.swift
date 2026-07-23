//  MachTime.swift
//  ClickGuardCore
//
//  Conversion from mach absolute time (the unit of CGEvent.timestamp) to
//  nanoseconds. On Intel the mach tick IS one nanosecond; on Apple Silicon
//  it is not (timebase 125/3), which is exactly the trap SPEC §3.4 warns
//  about — so the conversion goes through mach_timebase_info, once.

#if os(macOS)

import Darwin

enum MachTime {
    /// The machine's mach timebase, fetched once. (numer/denom — 1/1 on
    /// Intel, 125/3 on Apple Silicon.)
    private static let timebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()

    /// Converts a mach-absolute-time value (e.g. CGEvent.timestamp) to
    /// nanoseconds on the same uptime epoch that
    /// DispatchTime.now().uptimeNanoseconds uses — the two are directly
    /// comparable. (Multiply-first is safe: overflow would need centuries of
    /// uptime even at numer = 125.)
    static func nanos(fromMachAbsolute machTime: UInt64) -> UInt64 {
        machTime * UInt64(timebase.numer) / UInt64(timebase.denom)
    }
}

#endif
