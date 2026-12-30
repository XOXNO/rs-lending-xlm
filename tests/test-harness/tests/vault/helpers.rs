use position_nft::PositionNftClient;
use soroban_sdk::testutils::Address as _;
use soroban_sdk::token::{StellarAssetClient, TokenClient};
use soroban_sdk::{vec, Address, Env, Error, InvokeError, String};
use test_harness::{eth_preset, usdc_preset, LendingTest, BOB};
use vault_interface::{
    FeeConfig, MarketId, ProtocolConfig, ProtocolFee, RateLimit, Settings, VaultParams,
    WithdrawLimit,
};
use xoxno_vault::{Action, Allocation, VaultError, XoxnoVault, XoxnoVaultClient};

/// One USDC.
pub const U: i128 = 10_000_000;
pub const DAY: u64 = 86_400;
pub const OFFSET: u32 = 6;
pub const NO_LIMIT: RateLimit = RateLimit {
    cap: 0,
    window_secs: 0,
};

pub struct Fixture {
    pub t: LendingTest,
    pub id: Address,
    pub owner: Address,
    pub curator: Address,
    pub guardian: Address,
    pub allocator: Address,
    pub protocol_admin: Address,
    pub usdc: Address,
}

pub fn hub(hub_id: u32) -> MarketId {
    MarketId {
        hub_id,
        spoke_id: 1,
    }
}

pub fn no_fees(e: &Env) -> FeeConfig {
    FeeConfig {
        mgmt_fee_bps: 0,
        perf_fee_bps: 0,
        hurdle_rate_bps: 0,
        mgmt_partner_bps: 0,
        perf_partner_bps: 0,
        exit_fee_bps: 0,
        curator_recipient: Address::generate(e),
        partner_recipient: Address::generate(e),
    }
}

pub fn open_settings() -> Settings {
    Settings {
        tvl_cap: 0,
        min_idle_reserve: 0,
        deposit_limit: NO_LIMIT,
        whitelist_enabled: false,
    }
}

pub fn params(t: &LendingTest, who: &Address) -> VaultParams {
    let e = &t.env;
    VaultParams {
        name: String::from_str(e, "XOXNO USDC"),
        symbol: String::from_str(e, "xvUSDC"),
        asset: t.resolve_asset("USDC"),
        decimals_offset: OFFSET,
        owner: who.clone(),
        curator: who.clone(),
        guardian: who.clone(),
        allocators: vec![e, who.clone()],
        fees: no_fees(e),
        settings: open_settings(),
        withdraw_limit: WithdrawLimit { bps: 0, floor: 0 },
        gate: None,
        timelock_delay: DAY,
    }
}

pub fn protocol(t: &LendingTest) -> ProtocolConfig {
    ProtocolConfig {
        controller: t.controller_address(),
        admin: Address::generate(&t.env),
        fee: ProtocolFee {
            share_bps: 0,
            perf_floor_bps: 0,
            recipient: Address::generate(&t.env),
        },
    }
}

pub fn lending() -> LendingTest {
    LendingTest::new()
        .with_market(usdc_preset())
        .with_market(eth_preset())
        .with_market_liquidity("USDC", 1000.0)
        .build()
}

pub fn vault() -> Fixture {
    vault_with(|_, _| {})
}

pub fn vault_with(edit: impl FnOnce(&mut VaultParams, &mut ProtocolConfig)) -> Fixture {
    vault_on(lending(), edit)
}

pub fn vault_on(
    t: LendingTest,
    edit: impl FnOnce(&mut VaultParams, &mut ProtocolConfig),
) -> Fixture {
    let e = t.env.clone();
    let [owner, curator, guardian, allocator] = [(); 4].map(|_| Address::generate(&e));
    let mut params = VaultParams {
        curator: curator.clone(),
        guardian: guardian.clone(),
        allocators: vec![&e, allocator.clone()],
        ..params(&t, &owner)
    };
    let mut protocol = protocol(&t);
    edit(&mut params, &mut protocol);
    let protocol_admin = protocol.admin.clone();
    let usdc = params.asset.clone();
    let id = e.register(XoxnoVault, (params, protocol));
    Fixture {
        t,
        id,
        owner,
        curator,
        guardian,
        allocator,
        protocol_admin,
        usdc,
    }
}

/// Two listed hubs. The returned holder has 1000 USDC supplied in each.
pub fn two_hubs() -> (Fixture, Address, u32) {
    let mut v = vault();
    let second = v.open_hub(1000.0);
    v.list(1, 1_000_000 * U);
    v.list(second, 1_000_000 * U);
    let holder = v.depositor(2000 * U);
    v.allocate(1, 1000 * U);
    v.allocate(second, 1000 * U);
    (v, holder, second)
}

impl Fixture {
    pub fn c(&self) -> XoxnoVaultClient<'static> {
        XoxnoVaultClient::new(&self.t.env, &self.id)
    }

    pub fn user(&self, amount: i128) -> Address {
        let user = Address::generate(&self.t.env);
        StellarAssetClient::new(&self.t.env, &self.usdc).mint(&user, &amount);
        user
    }

    /// Funds a fresh user and deposits their full balance.
    pub fn depositor(&self, amount: i128) -> Address {
        let user = self.user(amount);
        self.deposit(&user, amount);
        user
    }

    pub fn donate(&self, amount: i128) {
        StellarAssetClient::new(&self.t.env, &self.usdc).mint(&self.id, &amount);
    }

    pub fn balance(&self, user: &Address) -> i128 {
        TokenClient::new(&self.t.env, &self.usdc).balance(user)
    }

    /// Asset value of the shares of `user`.
    pub fn value(&self, user: &Address) -> i128 {
        self.c().convert_to_assets(&self.c().balance(user))
    }

    pub fn deposit(&self, user: &Address, assets: i128) -> i128 {
        self.c().deposit(&assets, user, user, user)
    }

    pub fn redeem_all(&self, user: &Address) -> i128 {
        self.c().redeem(&self.c().balance(user), user, user, user)
    }

    pub fn open_hub(&mut self, liquidity: f64) -> u32 {
        let id = self.t.create_hub();
        self.t.list_market_on_hub(id, "USDC", liquidity);
        id
    }

    pub fn nft_owner(&self, account_id: u64) -> Option<Address> {
        let nft = PositionNftClient::new(&self.t.env, &self.t.position_nft);
        let missing = Error::from_contract_error(200); // Position NFT NonExistentToken
        match nft.try_owner_of(&u32::try_from(account_id).unwrap()) {
            Ok(Ok(owner)) => Some(owner),
            Err(Ok(error)) if error == missing => None,
            other => panic!("unexpected NFT owner result: {other:?}"),
        }
    }

    pub fn nft_count(&self) -> u32 {
        PositionNftClient::new(&self.t.env, &self.t.position_nft).balance(&self.id)
    }

    pub fn list(&mut self, hub_id: u32, cap: i128) {
        let curator = self.curator.clone();
        self.run(&curator, Action::RaiseCap(hub(hub_id), cap));
    }

    /// Submits `action`, waits for the timelock, and executes it.
    pub fn run(&mut self, caller: &Address, action: Action) {
        let id = self.c().submit_action(caller, &action);
        self.t.advance_time(self.c().get_state().timelock_delay);
        self.c().execute_action(&id);
    }

    pub fn allocate(&self, hub_id: u32, delta: i128) {
        self.c()
            .reallocate(&self.allocator, &self.leg(hub_id, delta));
    }

    pub fn leg(&self, hub_id: u32, delta: i128) -> soroban_sdk::Vec<Allocation> {
        vec![
            &self.t.env,
            Allocation {
                market: hub(hub_id),
                delta,
            },
        ]
    }

    pub fn settings(&self, edit: impl FnOnce(&mut Settings)) {
        let mut settings = self.c().get_state().settings;
        edit(&mut settings);
        self.c().set_settings(&self.curator, &settings);
    }

    pub fn borrow_usdc(&mut self, amount: f64) {
        self.t.supply(BOB, "ETH", 100.0);
        self.t.borrow(BOB, "USDC", amount);
    }
}

pub fn assert_vault_error<T: std::fmt::Debug, E: std::fmt::Debug>(
    result: Result<Result<T, E>, Result<Error, InvokeError>>,
    expected: VaultError,
) {
    match result {
        Err(Ok(error)) => assert_eq!(error, Error::from_contract_error(expected as u32)),
        other => panic!("expected {expected:?}, got {other:?}"),
    }
}
