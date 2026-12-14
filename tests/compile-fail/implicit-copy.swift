// EXPECT: borrowed and cannot be consumed
import ZeugwartSys
func keep(_ fd: borrowing OwnedFD) {
    let copy = fd
    _ = copy
}
