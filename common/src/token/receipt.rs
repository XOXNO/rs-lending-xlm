/// Computes the received amount in the token's base units.
pub(crate) fn checked_receipt(before: i128, after: i128) -> Option<i128> {
    after.checked_sub(before)
}
