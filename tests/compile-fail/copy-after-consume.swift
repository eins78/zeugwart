// EXPECT: consumed more than once
import ZeugwartSys
func copy(_ fd: consuming OwnedFD) -> Int32 {
    let raw = fd.take()
    let again = fd
    return raw + again.take()
}
