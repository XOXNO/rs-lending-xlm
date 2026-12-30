#![cfg_attr(not(test), no_main)]
//! Vault over the real controller and pool. The first chunk selects the fees
//! and limits, and each later chunk is one operation.

#[cfg(not(test))]
use libfuzzer_sys::fuzz_target;
use position_nft::PositionNftClient;
use soroban_sdk::testutils::Address as _;
use soroban_sdk::token::{StellarAssetClient, TokenClient};
use soroban_sdk::{vec, Address, String};
use stellar_fuzz::{assert_pool_accounting, edge_biased_amount, fraction, LendingTest, BOB};
use test_harness::{eth_preset, usdc_preset};
use vault_interface::{
    FeeConfig, MarketId, ProtocolConfig, ProtocolFee, RateLimit, Settings, VaultParams,
    WithdrawLimit,
};
use xoxno_vault::{Action, Allocation, XoxnoVault, XoxnoVaultClient};

#[path = "vault/scenarios.rs"]
mod scenarios;

const OP_WIDTH: usize = 4;
const MAX_OPS: usize = 12;
const USERS: usize = 3;
/// One USDC.
const U: i128 = 10_000_000;
const MAX_AMOUNT: i128 = 10_000 * U;
const DAY: u64 = 86_400;
/// Shares whose quoted value stands for the share price.
const PROBE: i128 = 1_000_000_000_000_000;
/// Asset units that the pool can round away in one operation, over two markets.
const ROUNDING: i128 = 4;
/// Withdrawal-limit floor that lets the last holders leave.
const EXIT_FLOOR: i128 = 100_000 * U;

struct Fixture {
    t: LendingTest,
    vault: XoxnoVaultClient<'static>,
    id: Address,
    usdc: Address,
    admin: Address,
    users: [Address; USERS],
    recipients: [Address; 3],
    hubs: [MarketId; 2],
}

fn setup(config: [u8; OP_WIDTH]) -> Fixture {
    let mut t = LendingTest::new()
        .with_market(usdc_preset())
        .with_market(eth_preset())
        .with_market_liquidity("USDC", 1000.0)
        .build();
    let second = t.create_hub();
    t.list_market_on_hub(second, "USDC", 1000.0);
    t.supply(BOB, "ETH", 100.0);

    let e = t.env.clone();
    let admin = Address::generate(&e);
    let users = [(); USERS].map(|_| Address::generate(&e));
    let recipients = [(); 3].map(|_| Address::generate(&e));
    let hubs = [1, second].map(|hub_id| MarketId {
        hub_id,
        spoke_id: 1,
    });
    let usdc = t.resolve_asset("USDC");
    let [fees, exit, limits, _] = config;
    let on = |bits: u8, bit: u8| u32::from(bits >> bit & 1);
    let params = VaultParams {
        name: String::from_str(&e, "Vault"),
        symbol: String::from_str(&e, "V"),
        asset: usdc.clone(),
        decimals_offset: 6 + u32::from(limits >> 4) % 5,
        owner: admin.clone(),
        curator: admin.clone(),
        guardian: admin.clone(),
        allocators: vec![&e, admin.clone()],
        fees: FeeConfig {
            mgmt_fee_bps: on(fees, 0) * 500,
            perf_fee_bps: on(fees, 1) * 3_000,
            hurdle_rate_bps: on(fees, 2) * 5_000,
            mgmt_partner_bps: on(fees, 3) * 2_500,
            perf_partner_bps: on(fees, 4) * 10_000,
            exit_fee_bps: u32::from(exit) % 101,
            curator_recipient: recipients[0].clone(),
            partner_recipient: recipients[1].clone(),
        },
        settings: Settings {
            tvl_cap: i128::from(on(limits, 0)) * 20_000 * U,
            min_idle_reserve: i128::from(on(limits, 1)) * 100 * U,
            deposit_limit: RateLimit {
                cap: i128::from(on(limits, 2)) * 5_000 * U,
                window_secs: DAY,
            },
            whitelist_enabled: false,
        },
        withdraw_limit: WithdrawLimit {
            bps: on(limits, 3) * 500,
            floor: i128::from(on(limits, 3)) * if limits & 128 == 0 { EXIT_FLOOR } else { U },
        },
        gate: None,
        timelock_delay: DAY,
    };
    let protocol = ProtocolConfig {
        controller: t.controller_address(),
        admin: admin.clone(),
        fee: ProtocolFee {
            share_bps: on(fees, 5) * 2_000,
            perf_floor_bps: on(fees, 6) * 500,
            recipient: recipients[2].clone(),
        },
    };
    #[cfg(test)]
    let contract = replay::RecordingVault;
    #[cfg(not(test))]
    let contract = XoxnoVault;
    let id = e.register(contract, (params, protocol));
    let vault = XoxnoVaultClient::new(&e, &id);
    let actions = hubs
        .clone()
        .map(|hub| vault.submit_action(&admin, &Action::RaiseCap(hub, 50_000 * U)));
    t.advance_time(DAY);
    for action in actions {
        vault.execute_action(&action);
    }
    Fixture {
        t,
        vault,
        id,
        usdc,
        admin,
        users,
        recipients,
        hubs,
    }
}

/// `value` as an amount up to `max`. It favours the bounds.
fn pick(value: u16, max: i128) -> i128 {
    if max < 2 {
        return max.max(1);
    }
    edge_biased_amount(u64::from(value), 1, max)
}

impl Fixture {
    fn fund(&self, to: &Address, amount: i128) {
        StellarAssetClient::new(&self.t.env, &self.usdc).mint(to, &amount);
    }

    fn cash(&self, of: &Address) -> i128 {
        TokenClient::new(&self.t.env, &self.usdc).balance(of)
    }

    fn price(&self) -> i128 {
        self.vault.convert_to_assets(&PROBE)
    }

    /// The price may not fall by more than `ROUNDING` asset units of the vault.
    fn assert_price_kept(&self, before: i128, op: &str) {
        let (after, total) = (self.price(), self.vault.total_assets() + 1);
        let lost = (before - after - 1).max(0);
        let allowed = after / total * ROUNDING + ROUNDING;
        assert!(
            lost <= allowed,
            "{op} lowered the share price: {before} -> {after}, total assets {total}"
        );
    }

    fn deposit(&self, user: &Address, value: u16, bounded: bool) {
        let assets = pick(value, MAX_AMOUNT);
        self.fund(user, assets);
        let fits = assets <= self.vault.max_deposit(user);
        let quote = self.vault.preview_deposit(&assets);
        let cash = self.cash(user);
        let result = if bounded {
            self.vault
                .try_deposit_min(&assets, &quote, user, user, user)
        } else {
            self.vault.try_deposit(&assets, user, user, user)
        };
        match result {
            Ok(Ok(shares)) => {
                assert_eq!(shares, quote, "deposit differs from its preview");
                assert_eq!(cash - self.cash(user), assets);
                let worth = self.vault.preview_redeem(&shares);
                assert!(worth <= assets, "deposit of {assets} is worth {worth}");
            }
            _ => assert!(!fits || quote == 0, "deposit within its limit failed"),
        }
    }

    fn mint(&self, user: &Address, value: u16, bounded: bool) {
        let shares = pick(value, self.vault.convert_to_shares(&MAX_AMOUNT));
        let quote = self.vault.preview_mint(&shares);
        self.fund(user, quote);
        let fits = quote <= self.vault.max_deposit(user);
        assert_eq!(fits, shares <= self.vault.max_mint(user));
        let cash = self.cash(user);
        let result = if bounded {
            self.vault.try_mint_max(&shares, &quote, user, user, user)
        } else {
            self.vault.try_mint(&shares, user, user, user)
        };
        match result {
            Ok(Ok(assets)) => {
                assert_eq!(assets, quote, "mint differs from its preview");
                assert_eq!(cash - self.cash(user), assets);
                let worth = self.vault.preview_redeem(&shares);
                assert!(worth <= assets, "mint for {assets} is worth {worth}");
            }
            _ => assert!(!fits, "mint within its limit failed"),
        }
    }

    fn withdraw(&self, user: &Address, value: u16, bounded: bool) {
        let max = self.vault.max_withdraw(user);
        if max == 0 {
            return;
        }
        let (assets, held) = (pick(value, max), self.vault.balance(user));
        let quote = self.vault.preview_withdraw(&assets);
        let cash = self.cash(user);
        let shares = if bounded {
            self.vault.withdraw_max(
                &assets,
                &quote,
                user,
                user,
                user,
                &(self.cash(&self.id) >= assets),
            )
        } else {
            self.vault.withdraw(&assets, user, user, user)
        };
        assert_eq!(shares, quote, "withdraw differs from its preview");
        assert_eq!(held - self.vault.balance(user), shares);
        assert_eq!(self.cash(user) - cash, assets);
    }

    fn redeem(&self, user: &Address, value: u16, bounded: bool) {
        let max = self.vault.max_redeem(user);
        if max == 0 {
            return;
        }
        assert!(max <= self.vault.balance(user));
        assert!(self.vault.preview_redeem(&max) > 0, "zero-payout maximum");
        let shares = pick(value, max);
        let quote = self.vault.preview_redeem(&shares);
        if quote == 0 {
            return;
        }
        let cash = self.cash(user);
        let assets = if bounded {
            self.vault.redeem_min(
                &shares,
                &quote,
                user,
                user,
                user,
                &(self.cash(&self.id) >= quote),
            )
        } else {
            self.vault.redeem(&shares, user, user, user)
        };
        assert_eq!(assets, quote, "redeem differs from its preview");
        assert_eq!(self.cash(user) - cash, assets);
    }

    fn reallocate(&self, hub: usize, out: bool, value: u16) {
        let amount = pick(value, self.vault.total_assets());
        let legs = vec![
            &self.t.env,
            Allocation {
                market: self.hubs[hub].clone(),
                delta: if out { -amount } else { amount },
            },
        ];
        let before = (
            self.cash(&self.id),
            self.vault.total_supply(),
            self.vault.total_assets(),
        );
        if !matches!(self.vault.try_reallocate(&self.admin, &legs), Ok(Ok(_))) {
            assert_eq!(
                before,
                (
                    self.cash(&self.id),
                    self.vault.total_supply(),
                    self.vault.total_assets()
                )
            );
        }
    }

    fn borrow(&mut self, hub: usize, size: u8) {
        let account = self.t.account_id(BOB);
        let hub_id = self.hubs[hub].hub_id;
        let amount = fraction(size) * 5_000.0;
        let _ = self
            .t
            .try_borrow_on_hub(hub_id, BOB, account, "USDC", amount);
    }

    fn repay_all(&mut self) {
        let e = self.t.env.clone();
        let bob = self.t.get_or_create_user(BOB);
        let account = self.t.account_id(BOB);
        for hub in self.hubs.clone() {
            self.fund(&bob, 1_000_000 * U);
            let key = common::types::HubAssetKey {
                hub_id: hub.hub_id,
                asset: self.usdc.clone(),
            };
            let _ = self
                .t
                .ctrl_client()
                .try_repay(&bob, &account, &vec![&e, (key, 1_000_000 * U)]);
        }
    }

    /// Checks that hold after every operation.
    fn assert_books(&self) {
        let held: i128 = self
            .users
            .iter()
            .chain(&self.recipients)
            .map(|user| self.vault.balance(user))
            .sum();
        assert_eq!(held, self.vault.total_supply(), "shares without a holder");

        let nft = PositionNftClient::new(&self.t.env, &self.t.position_nft);
        let state = self.vault.get_state();
        assert!(state.protocol_mark <= state.high_water_mark);
        let apr = self.vault.get_apr();
        assert!(apr.before_fees >= 0 && apr.after_fees <= apr.before_fees + 1);
        let accounts = state.accounts;
        assert_eq!(accounts.len(), nft.balance(&self.id), "account not tracked");
        let controller = self.t.ctrl_client();
        for (spoke, account) in accounts.iter() {
            assert_eq!(nft.owner_of(&u32::try_from(account).unwrap()), self.id);
            assert_eq!(controller.get_account_attributes(&account).spoke_id, spoke);
            let (supplies, debts) = controller.get_account_positions(&account);
            assert!(!supplies.is_empty() && debts.is_empty());
            for (key, position) in supplies.iter() {
                assert!(position.scaled_amount > 0);
                assert_eq!(key.asset, self.usdc);
                assert!(state
                    .markets
                    .iter()
                    .any(|m| m.id.spoke_id == spoke && m.id.hub_id == key.hub_id));
            }
        }
        assert_pool_accounting(&self.t, &["USDC", "ETH"]);
    }

    /// With the debt repaid and the pause over, every holder can leave.
    fn assert_all_can_leave(&mut self) {
        self.repay_all();
        self.t.advance_time(15 * DAY);
        // For deliberately tight windows, settle a quoted partial exit,
        // verify its payout, then pass the normal timelock to disable the limit.
        // Keep the whole-exit assertion below for every configuration.
        if self.vault.get_state().withdraw_limit.floor == U {
            for user in self.users.clone() {
                self.redeem(&user, u16::MAX, true);
            }
            self.assert_books();
            let id = self.vault.submit_action(
                &self.admin,
                &Action::SetWithdrawLimit(WithdrawLimit { bps: 0, floor: 0 }),
            );
            self.t.advance_time(DAY);
            self.vault.execute_action(&id);
        }
        let holders = self.users.iter().chain(&self.recipients);
        for user in holders {
            let shares = self.vault.balance(user);
            if self.vault.preview_redeem(&shares) == 0 {
                continue;
            }
            assert_eq!(self.vault.max_redeem(user), shares, "exit is not whole");
            self.vault.redeem(&shares, user, user, user);
            // The exit of a fee recipient can mint new fee shares to it.
            if self.users.contains(user) {
                assert_eq!(self.vault.balance(user), 0);
            }
        }
    }
}

#[cfg(not(test))]
fuzz_target!(|data: &[u8]| run(data));

#[cfg(test)]
#[path = "vault/replay.rs"]
mod replay;

fn run(data: &[u8]) {
    let mut chunks = data
        .as_chunks::<OP_WIDTH>()
        .0
        .iter()
        .map(|c| [c[0], c[1], c[2], c[3]]);
    let Some(config) = chunks.next() else { return };
    let ops: Vec<_> = chunks.take(MAX_OPS).collect();
    if ops.is_empty() {
        return;
    }

    let mut f = setup(config);
    f.start(config[3]);
    for [kind, who, high, low] in ops {
        let value = u16::from_be_bytes([high, low]);
        let user = f.users[usize::from(who) % USERS].clone();
        let hub = usize::from(who & 1);
        let before = f.price();
        let op = match kind % 12 {
            1 if who & 64 != 0 && f.vault.balance(&user) > 0 => {
                let held = f.vault.balance(&user);
                let amount = pick(value, held);
                let cash = f.cash(&user);
                f.vault.burn(&user, &amount);
                assert_eq!(f.vault.balance(&user), held - amount);
                assert_eq!(f.cash(&user), cash);
                "burn"
            }
            0 | 1 => {
                f.deposit(&user, value, who & 128 != 0);
                "deposit"
            }
            2 => {
                f.mint(&user, value, who & 128 != 0);
                "mint"
            }
            3 => {
                f.withdraw(&user, value, who & 128 != 0);
                "withdraw"
            }
            4 => {
                f.redeem(&user, value, who & 128 != 0);
                "redeem"
            }
            5 | 6 => {
                f.reallocate(hub, who & 2 != 0, value);
                "reallocate"
            }
            7 => {
                f.borrow(hub, high);
                "borrow"
            }
            8 => {
                f.fund(&f.id, pick(value, 100 * U));
                "donation"
            }
            9 => {
                f.vault.harvest_fees();
                "harvest"
            }
            10 => {
                let _ = f
                    .vault
                    .try_set_paused(&f.admin, &(who & 1 != 0), &(who & 2 != 0));
                "pause"
            }
            _ => {
                f.t.advance_time((u64::from(value) % (60 * 24) + 1) * 3_600);
                ""
            }
        };
        // Management fees lower the price as time passes. Nothing else may.
        if !op.is_empty() {
            f.assert_price_kept(before, op);
        }
        f.assert_books();
    }
    f.assert_all_can_leave();
}
