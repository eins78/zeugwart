// clock_gettime takes a pointer, so it lives here.
import Darwin

public enum Clock {
    /// Nanoseconds since the Unix epoch (CLOCK_REALTIME).
    public static func realtimeNs() -> Int64 {
        var ts = timespec()
        _ = unsafe clock_gettime(CLOCK_REALTIME, &ts)
        return Int64(ts.tv_sec) * 1_000_000_000 + Int64(ts.tv_nsec)
    }

    /// Nanoseconds of a clock that never steps (CLOCK_UPTIME_RAW), for deadlines.
    public static func monotonicNs() -> UInt64 {
        clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
    }

    /// The calling process's real uid.
    public static func currentUID() -> UInt32 {
        UInt32(getuid())
    }
}

// getrlimit and setrlimit take a pointer as well.
public enum DescriptorLimit {
    /// Raises the soft limit on open descriptors to the hard limit, at most OPEN_MAX (launchd starts
    /// an agent with a soft limit of 256), and returns the soft limit in force afterwards
    /// (is.ars.zeugwart.WIRE-017). If the limit cannot be read, 256 is assumed.
    public static func raise() -> Int {
        var rl = rlimit()
        guard unsafe getrlimit(RLIMIT_NOFILE, &rl) == 0 else { return 256 }
        let wanted = min(rl.rlim_max, rlim_t(OPEN_MAX))
        if rl.rlim_cur < wanted {
            var raised = rl
            raised.rlim_cur = wanted
            if unsafe setrlimit(RLIMIT_NOFILE, &raised) == 0 { rl = raised }
        }
        return Int(clamping: rl.rlim_cur)
    }
}
