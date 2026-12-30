# Earlier Stellar testnet vault exercise

See the [later receipts](HISTORY.md) and [current audit candidate](../AUDIT.md).

On 2026-12-27 we deployed XLM vaults directly with the one-minute
`short-timelock` feature, six extra share decimals, a 100 XLM TVL limit and
whitelisting. The normal minimum delay is one day. The optimized test binary
was 78,908 bytes (`d669a4232606202f9aef847b5060f42158ea19fe86090f221ec50c529f33e8f8`).
The normal stripped build was 78,864 bytes, above the project's 64,000-byte target.

[Receipts](testnet-receipts.json) are in ledger order. Each hash was checked
against the transaction envelope and result from Horizon. Simulations have no
transaction hash. Testnet resets can invalidate these links.

## Routes

| Route | Deployment used |
| --- | --- |
| XOXNO | Controller `CCXRWJ6SIU2WPFEGLFGJVITPL57QAYIMIO6OAM2NBGNDQSSCK2FFV3F3`, spoke 1, hub 1 |
| Blend | TestnetV2b `CAPBMXIQTICKWFPWFDJWMAKBXBPJZUKLNONQH3MLPLLBKQ643CYN5PRW` |
| Precept | `CCTFGEAHVG2B374OQ6UAD7RACFFJGU5DZHBG4W3XAKIZSCSA7JUQMQOK`, redeployed mainnet binary `acf7a128074d4d9c34b4ac4e8ab46cc1148eb353eb3908ad0faf922851728086` |
| KLend | `CAVZBJSSENTMZJW3K2PR66FTBPJTZBPRGO3PDFOVJYMHITFHTPKFCKYP`, reserve 0 in market 3 or 5 |
| KVault | `CA6CH73WA442EDSR6UWLYLJQSBW3JR2QODQM6IGRTH7WWADV5LO3WXV6`, vault 0 over KLend 5/0 |

Precept used isolated supply-only state, a mock backstop and XLM for decimals.
KVault used the testnet binary in a fresh XLM instance with zero fees and one
reserve. A keeper submitted `invest` separately. The inner vault retains its
own 0.0001 XLM seed. Neither fixture represents production liquidity, oracle
behavior or a third party's live vault configuration.

## Allocation and exits

| Test | Result |
| --- | --- |
| Four direct providers, 4 XLM each and 4 idle | Withdrew 1, moved 2 from KLend 5/0 to Precept and 1 from idle to XOXNO, then [redeemed 18.9999999 XLM](https://stellar.expert/explorer/testnet/tx/b3e214c0ca8a7466a2b51e992bd01405f6edc2afb9d93fa281f92b9c62f0e6a5). |
| KVault only | Withdrew 2 of 10 XLM and [redeemed 8](https://stellar.expert/explorer/testnet/tx/5836ae15c453aff6fd6567879477fd754d691c6f81f72ebc0e542056853e0552). |
| Five routes, 5 XLM each | Replaced direct KLend 5/0 with 3/0 to avoid overlap with KVault. The first build exceeded the transaction budget in simulation. Pulling KVault to idle first allowed a [staged exit](https://stellar.expert/explorer/testnet/tx/e17e7bd2a8b9e1aaaa03c8c251c88eec43f275b5f26c0be75a603fecad5c20bc). |
| Same five routes, optimized build | [One redemption](https://stellar.expert/explorer/testnet/tx/e553b39b90d8ed9471f9d85cc485a4492ae64763c008eb03e53b116f2ef0eb30) returned 24.9999999 XLM. Supply, assets, provider positions and KVault allowance cleared. |

The initial mixed and nested contracts were
`CAPO5TDVHYT26UYP4FPAQL5SJSAGWLBB5GRFSY6UCUFLFWMKD2GKXG6U` and
`CBB4VEQ7XVYV6O65256X33ACWTZPB3CGXB2OAD4HWJTWAQ2BAK4EDMAE`.
The optimized contract was `CCIB7UVQAKW2SKLGWPKZJAFU7XD46CTXABKZCBD5QSJ6AMNDQPEEGRUB`.
The one-stroop difference in the mixed runs arose on the Blend leg.
Controller accounts 432–434 were gone and NFT owner queries returned error 200.

## Fees on the optimized contract

The second cycle started with a 25 XLM deposit and two mints costing 1 XLM
each. All five routes held 5 XLM each. The protocol share was 20% with a 5%
performance floor. Timelocked settings charged 5% annual management, 20%
performance with a 5% hurdle and 1% on exit. The partner received 25% of
remaining management shares and 30% of remaining performance shares.
The curator and depositor shared an address. The protocol and partner used
separate funded accounts.

A controlled 1 XLM transfer provided a measurable gain. The [harvest](https://stellar.expert/explorer/testnet/tx/bc97be7fb483bb85a448d2ab7f34462c37b2e1a782f34c431c32ae445ec0e27a)
minted 6,416,975 management and 1,942,426,824,698 performance share units.
The protocol received 485,609,932,015 units, the partner 437,046,736,218
and the curator 1,019,776,573,440. Ten seconds later the next harvest
minted only 4,308,760 management units. Eight accruals through ledger
6473860 matched an independent integer calculation using ledger timestamps.

A net 1 XLM idle withdrawal charged 101,011 stroops, paid as 98,104,221,795
partner share units. Redeeming 1,000,000,000,000 share units paid 1,019,332
stroops net and charged 10,297 stroops. The first exit's share burn implies
a NAV one stroop above the earlier snapshot plus the donation.

### Submission caveat

A [guardian action](https://stellar.expert/explorer/testnet/tx/9d3b25e4745f274e0ef7e146d58bfb4c88970f87c5c16c91635dc6734240fb82)
and a [gate action](https://stellar.expert/explorer/testnet/tx/6b9b36d96f1166743ebdd65f4c22e368cf704efc710c848a752d32facdd6a192)
failed on a write to `TotalSupply` outside the simulated write footprint.
This is consistent with simulating immediately after accrual and submitting
in a later ledger when fees became payable. Both succeeded after fresh simulation and resubmission. Clients should check the previous result before retrying and
rebuild the transaction from a fresh simulation. This timing risk remains.

## Interface and state coverage

The deployed ABI listed 56 methods in addition to the constructor. The
following 23 reads were simulated on the funded, fee-bearing vault.

| Group | Methods |
| --- | --- |
| Share token | `name`, `symbol`, `decimals`, `balance`, `allowance`, `total_supply` |
| Vault | `query_asset`, `total_assets`, `get_apr`, `get_state`, `get_fees`, `get_pending_actions`, `is_whitelisted` |
| Quotes | `convert_to_shares`, `convert_to_assets`, `preview_deposit`, `preview_mint`, `preview_withdraw`, `preview_redeem`, `max_deposit`, `max_mint`, `max_withdraw`, `max_redeem` |

For each funded route, separate simulations added 0.1 XLM, pulled 0.1 XLM,
pulled the entire position, attempted excess supply and attempted premature
removal. All eight entry and exit variants simulated successfully with fees
enabled. With the daily limit removed, a 24 XLM net withdrawal required
235,445,906,846,603 share units. A separate simulation redeeming
249,000,000,000,000 units returned 25.3816262 XLM.

| Simulated condition | Observed result |
| --- | --- |
| Both directions paused | Both maximums zero, errors 905 and 906 |
| Identity gate missing the required function | Zero deposit capacity, error 907. A withdrawal simulation succeeded. |
| Zero deposit, TVL overflow, deposit and withdrawal rate limits | 903, 908 and 909 |
| Insufficient idle liquidity or breach of minimum idle reserve | 910 and 914 |
| Nonempty route, excess supply, incomplete withdrawal queue | 912, 913 and 915 |
| Absent action, early execution and unmet bounds on all four bounded calls | 917, 918 and 922 |
| Sweep of XLM, vault shares, direct cTokens or nested shares | 902 |
| Excessive fee rates, invalid limit settings, invalid cap or delay changes | 902 |

An approval of 1,000,000,000,000 units followed by a delegated transfer of
200,000,000,000 and delegated burn of 1,000,000,000 left 799,000,000,000.
Direct transfer and burn did not consume this approval.

All 33 state-changing methods had at least one successful submitted
transaction on the optimized mixed vault. We decoded the Horizon transaction
envelopes and compared the invoked methods and the 23 reads with the deployed
ABI. The recorded simulation matrix included 80 successful calls and 50
expected contract rejections. Repeated calls and multiple states count
separately. The 23 reads ran again after the holder exited.

The governance cycle included all seven action types, veto and execution,
an allocator grant and revocation, a reversed queue, a curator change,
two-step ownership transfers, protocol admin handoffs and restoration of the
original roles. The revoked allocator received 901. The vault swept 0.1 XLM
worth of unrelated test vault shares and the recipient redeemed them.
After disabling fees and consolidating holders, we withdrew 0.5 XLM and
redeemed 26.3980669 XLM. The disabled Precept route could then be removed.

### Last share and position ownership

After that redemption supply was zero and XOXNO still held one stroop.
Account 435 still existed, the vault still tracked it and the NFT owner was
the vault. The [allocator's full pull](https://stellar.expert/explorer/testnet/tx/21eef0ec38058a7252ca39899d8ae2119e116d189eba959b779e8030b57082a8)
moved that stroop to idle. The vault account map then cleared, the controller
reported no account and the NFT owner lookup returned error 200.
The residual affects the next share quote. With zero supply, one stroop
and six extra decimals, a 1 XLM deposit previews 5,000,000,000,000 units
instead of the initial 10,000,000,000,000.

## Protocol floor and five-route fee settlement

The fourth deployment, `CDAJOPIVBZX2XFRFTZL5WE4IVRZ3SAEEYL7JOZDIODQUEXME352HMPRL`,
charged a 5% protocol performance floor, zero curator performance and management
fees and a 1% exit fee. Protocol and partner payments went to a second account.
It allocated 5 XLM to each route and received a controlled 1 XLM gain.
The keeper investment submission timed out and had no Horizon receipt.
After checking account history, we submitted it again successfully.

The harvest minted 481,694,605,080 units to the protocol alone.
The [holder redemption](https://stellar.expert/explorer/testnet/tx/7d1190f41660dde87c7a3ddd16aaca046732d4b227bcd2cbcab6e8063231e4bf)
paid 25.6904999 XLM after a 0.2595 XLM exit fee. After the timelocked exit
fee reset and protocol floor reset, the [fee recipient](https://stellar.expert/explorer/testnet/tx/8af792805c08191603ffa4374a79976d55c6d4e43006af1d0f9e86bbd492a24b)
redeemed 2,981,694,605,446 share units for 0.3094999 XLM. One KLend receipt
unit remained. A [full allocator pull](https://stellar.expert/explorer/testnet/tx/6ba38b28b4be30d556325fd1cbc96e3631852a9d1dac0486aa20f9ea6f36e8c1)
converted it to one idle stroop.

Final checks on both fee runs found zero supply, one idle stroop each, zero
direct and nested receipt balances, zero nested allowance, empty Blend and
Precept positions and no pending actions. Accounts 435 and 436 were absent
and both NFT lookups returned error 200.

Across all runs Horizon confirmed 156 successful transactions and two
failed submissions. The separate timeout is excluded. Method coverage does
not exhaust state combinations. Long-term pause exhaustion and refill,
year-long accrual, defaults, provider upgrades, production gates and every
possible withdrawal order were outside the live run. A provider upgrade or a
change in nested vault terms can still block valuation and exits.
