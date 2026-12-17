///|
/// Pure MoonBit compute module. Exported functions are usable two ways:
///  - imported as a normal MoonBit package (`@compute.fib`), and
///  - imported standalone as `./compute/compute.mbt?wasm` (see `entry.mjs`).
#export_name("fib")
pub fn fib(n : Int) -> Int {
  if n <= 1 {
    n
  } else {
    fib(n - 1) + fib(n - 2)
  }
}

///|
/// A tiny deterministic checksum: sum of the character codes of `s`.
#export_name("checksum")
pub fn checksum(s : String) -> Int {
  let mut sum = 0
  for c in s {
    sum = sum + c.to_int()
  }
  sum
}
