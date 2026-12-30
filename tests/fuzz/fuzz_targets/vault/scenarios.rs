//! Optional prefixes put the random operation stream into a known, checked state.
use super::*;

impl Fixture {
    pub(super) fn start(&mut self, selector: u8) {
        let v = &self.vault;
        let e = &self.t.env;
        assert_eq!(v.query_asset(), self.usdc);
        assert_eq!(v.name(), String::from_str(e, "Vault"));
        assert_eq!(v.symbol(), String::from_str(e, "V"));
        assert_eq!(10_i128.pow(v.decimals() - 7), v.get_state().virtual_shares);
        let variant = selector & 63;
        match selector >> 6 {
            0 => return,
            1 => self.shares(variant),
            2 => self.governance(variant),
            _ => self.relist(variant),
        }
        self.assert_books();
    }

    fn initial_deposit(&self, assets: i128) -> i128 {
        let user = &self.users[0];
        self.fund(user, assets);
        let shares = self.vault.preview_deposit(&assets);
        assert_eq!(
            self.vault.deposit_min(&assets, &shares, user, user, user),
            shares
        );
        shares
    }

    fn shares(&self, variant: u8) {
        let v = &self.vault;
        let [owner, operator, recipient] = &self.users;
        let issued = self.initial_deposit(500 * U);
        let n = issued / (5 + i128::from(variant));
        let expiry = self.t.env.ledger().sequence() + 100;
        v.approve(owner, operator, &(2 * n), &expiry);
        v.transfer(owner, recipient, &n);
        v.transfer_from(operator, owner, recipient, &n);
        assert_eq!(v.allowance(owner, operator), n);
        assert_eq!(v.total_supply(), issued);
        v.burn(owner, &n);
        assert_eq!(v.total_supply(), issued - n);
        // The first burn raises the price. The next burn settles that gain
        // on the remaining shares. Compute both floors independently.
        let state = v.get_state();
        let wad = 10_i128.pow(18);
        let one = wad * state.virtual_shares;
        let remaining = issued - n;
        let effective = remaining + state.virtual_shares;
        let assets = 500 * U + 1;
        let mark = one * assets / effective;
        let gain = (mark - wad) * remaining / one;
        let rate = state
            .fees
            .perf_fee_bps
            .max(state.protocol_fee.perf_floor_bps);
        let fee = gain * i128::from(rate) / 10_000;
        let minted = fee * effective / (assets - fee);
        v.burn_from(operator, owner, &n);
        assert_eq!(v.allowance(owner, operator), 0);
        assert_eq!(v.balance(owner), issued - 4 * n);
        assert_eq!(v.balance(recipient), 2 * n);
        assert_eq!(v.total_supply(), issued - 2 * n + minted);
        assert_eq!(v.total_assets(), 500 * U);
    }

    fn governance(&mut self, variant: u8) {
        let v = &self.vault;
        let e = self.t.env.clone();
        let admin = &self.admin;
        let next = &self.users[0];
        v.set_allocator(admin, next, &true);
        let order = soroban_sdk::vec![&e, self.hubs[1].clone(), self.hubs[0].clone()];
        v.set_withdraw_queue(next, &order);
        assert_eq!(v.get_state().markets.first().unwrap().id, self.hubs[1]);
        let mut settings = v.get_state().settings;
        settings.whitelist_enabled = true;
        v.set_settings(admin, &settings);
        for user in &self.users {
            v.set_whitelist(admin, &soroban_sdk::vec![&e, user.clone()], &true);
            assert!(v.is_whitelisted(user));
        }
        v.set_curator(next);
        assert!(v.get_state().allocators.is_empty());
        v.set_curator(admin);
        for owner in [next, admin] {
            v.propose_owner(owner);
            v.accept_owner();
            assert_eq!(v.get_state().owner, *owner);
        }
        v.set_protocol_admin(next);
        let mut protocol = v.get_state().protocol_fee;
        protocol.share_bps = u32::from(variant) * 30;
        v.set_protocol_fee(&protocol);
        assert_eq!(v.get_state().protocol_fee, protocol);
        v.set_protocol_admin(admin);

        let delay = 2 * DAY;
        v.increase_timelock(&delay);
        let veto = v.submit_action(admin, &Action::SetGuardian(next.clone()));
        v.veto_action(admin, &veto);
        assert!(v.get_pending_actions().is_empty());
        let mut fees = v.get_fees();
        fees.exit_fee_bps = u32::from(variant);
        let actions = [
            Action::SetFees(fees.clone()),
            Action::SetProtocolFloor(501 + u32::from(variant)),
            Action::SetWithdrawLimit(WithdrawLimit {
                bps: 500,
                floor: EXIT_FLOOR,
            }),
            Action::SetGate(None),
            Action::LowerTimelock(DAY),
        ];
        let ids = actions.map(|a| v.submit_action(admin, &a));
        assert_eq!(v.get_pending_actions().len(), ids.len() as u32);
        self.t.advance_time(delay);
        for id in ids {
            v.execute_action(&id);
        }
        assert!(v.get_pending_actions().is_empty());
        assert_eq!(v.get_fees(), fees);
        assert_eq!(
            v.get_state().protocol_fee.perf_floor_bps,
            501 + u32::from(variant)
        );
        assert_eq!(v.get_state().timelock_delay, DAY);

        let reward = self.t.resolve_asset("ETH");
        let amount = 1 + i128::from(variant);
        let token = TokenClient::new(&e, &reward);
        let before = token.balance(next);
        StellarAssetClient::new(&e, &reward).mint(&self.id, &amount);
        v.sweep_reward(admin, &reward, next);
        assert_eq!(token.balance(next), before + amount);
        assert_eq!(token.balance(&self.id), 0);
        assert_eq!(v.total_assets(), 0);
    }

    fn relist(&mut self, variant: u8) {
        let v = &self.vault;
        let admin = &self.admin;
        let mut market = v.get_state().markets.get(u32::from(variant & 1)).unwrap();
        let id = market.id.clone();
        let shares = self.initial_deposit(500 * U);
        let legs = |delta| {
            soroban_sdk::vec![
                &self.t.env,
                Allocation {
                    market: id.clone(),
                    delta,
                },
            ]
        };
        v.reallocate(admin, &legs((100 + i128::from(variant)) * U));
        self.assert_books();
        v.decrease_cap_bps(admin, &id, &5000);
        v.decrease_cap(admin, &id, &0);
        v.set_paused(admin, &true, &false);
        let before = v.get_state();
        v.reallocate(admin, &legs(i128::MIN));
        let after = v.get_state();
        assert_eq!(before.last_accrual_ts, after.last_accrual_ts);
        assert_eq!(before.high_water_mark, after.high_water_mark);
        assert_eq!(before.protocol_mark, after.protocol_mark);
        assert!(after.accounts.is_empty());
        assert_eq!(v.total_supply(), shares);
        assert_eq!(self.cash(&self.id), 500 * U);
        v.remove_market(admin, &id);
        assert_eq!(v.get_state().markets.len(), 1);
        v.set_paused(admin, &false, &false);
        market.cap_bps = 1 + u32::from(variant) * 150;
        let action = v.submit_action(admin, &Action::Configure(market.clone()));
        self.t.advance_time(DAY);
        v.execute_action(&action);
        assert_eq!(v.get_state().markets.last().unwrap(), market);
    }
}
