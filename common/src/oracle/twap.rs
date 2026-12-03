//! Shared arithmetic for Reflector TWAP validation and averaging.

/// Minimum span in seconds for the requested number of observations.
pub fn twap_required_span(records: u32, resolution: u32) -> u64 {
    // The product of two u32 values fits in u64.
    u64::from(records.saturating_sub(1)) * u64::from(resolution)
}

/// Checks spacing after the separate future-timestamp check.
pub fn twap_spacing_valid(newer: u64, older: u64, resolution: u32) -> bool {
    newer
        .checked_sub(older)
        .is_some_and(|spacing| spacing >= u64::from(resolution))
}

/// Rejects a nonpositive observation or an overflowing sum.
pub fn try_add_twap_price(sum: i128, price: i128) -> Option<i128> {
    if price <= 0 {
        return None;
    }
    sum.checked_add(price)
}

/// Computes the mean of a nonempty history.
pub fn finish_twap_mean(sum: i128, len: u32) -> Option<i128> {
    if len == 0 {
        return None;
    }
    Some(sum / i128::from(len))
}
