// EXPECT: consumed more than once
import ZeugwartSys
func twice(_ fd: consuming OwnedFD) -> Int32 {
    let a = fd.take()
    let b = fd.take()
    return a + b
}
