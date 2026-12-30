//! Role checks, and who may hold shares.

use soroban_sdk::{assert_with_error, Address, Env};
use vault_interface::GateClient;

use crate::errors::VaultError;
use crate::storage::is_whitelisted;
use crate::types::State;

impl State {
    /// Owner only.
    pub(crate) fn require_owner(&self, e: &Env, caller: &Address) {
        caller.require_auth();
        assert_with_error!(e, *caller == self.owner, VaultError::Unauthorized);
    }

    /// Curator or owner.
    pub(crate) fn require_curator(&self, e: &Env, caller: &Address) {
        caller.require_auth();
        let allowed = *caller == self.curator || *caller == self.owner;
        assert_with_error!(e, allowed, VaultError::Unauthorized);
    }

    /// Guardian, curator, or owner.
    pub(crate) fn require_guardian(&self, e: &Env, caller: &Address) {
        caller.require_auth();
        let allowed = *caller == self.guardian || *caller == self.curator || *caller == self.owner;
        assert_with_error!(e, allowed, VaultError::Unauthorized);
    }

    /// Allocator, curator, or owner.
    pub(crate) fn require_allocator(&self, e: &Env, caller: &Address) {
        caller.require_auth();
        let allowed =
            self.allocators.contains(caller) || *caller == self.curator || *caller == self.owner;
        assert_with_error!(e, allowed, VaultError::Unauthorized);
    }

    pub(crate) fn may_hold(&self, e: &Env, user: &Address) -> bool {
        let listed = !self.settings.whitelist_enabled || is_whitelisted(e, user);
        // Any failure of the gate refuses the user. The function name is fixed,
        // because the vault would authorize a transfer of its own assets.
        listed
            && self.gate.as_ref().is_none_or(|gate| {
                let result = GateClient::new(e, gate).try_verify_identity(user);
                matches!(result, Ok(Ok(())))
            })
    }

    pub(crate) fn require_whitelisted(&self, e: &Env, user: &Address) {
        assert_with_error!(e, self.may_hold(e, user), VaultError::NotWhitelisted);
        if self.settings.whitelist_enabled {
            crate::storage::renew_whitelist(e, user);
        }
    }
}
