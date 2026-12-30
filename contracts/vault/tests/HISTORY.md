# Historical testnet evidence

These runs used earlier binaries. See the [audit candidate](../AUDIT.md) for current hashes.

## Before the module reorganization

| Stripped vault WASM | Bytes | SHA-256 |
| --- | ---: | --- |
| Standard | 78,888 | `a5c027991c35113de8258c4d9b98538b0399583b5d5d757d936940c5765ab302` |
| Short timelock | 78,932 | `e4344128f626f13c5fe3693c8b349f3cecdfc4d2734b92f05e118f4db009a9e4` |

The [68 successful transactions](refactor-receipts.csv) include deployment
and helper calls. We checked their hashes and source accounts against Horizon.
The runs exercised 33 vault methods through transactions and 23 through
read-only simulations on the mixed vault. The simulations have no transaction
hashes. Together these cover all 56 public methods across the two builds.

- **Standard** `CASGLHAKRB4WK7RZQKNLHKMRUTQEQGIMK3ANYZPEH4GJLJFB33DLYZ44`.
  The factory deployment returned all 10 test XLM after three harvests and
  a protocol fee change. Assets and share supply ended at zero.
- **Mixed, short timelock** `CDKKF2W7J7VKU6NNXWEJB5KR5565IHPSBXK6JEDG7UWWS2EVAKJENNQW`.
  XOXNO, Blend, an isolated Precept deployment, KLend and an isolated KVault
  over a separate KLend market returned 24.9999999 of 25 test XLM in one
  redemption. Assets and supply ended at zero. A second 10 XLM cycle tested
  a full pull with deposits paused and the route cap at zero. Both fee marks
  and the last accrual timestamp stayed unchanged. The exit returned 10 XLM.
  Controller accounts 439 and 440 were closed and both NFT lookups reported
  missing tokens. Receipt balances and the nested allowance were zero.
- **Extra and roles, short timelock** `CDZ5DDSZ3IIIWVM6ZJFOBZ342ZJOKPGERYZNPVURAVU7CLKSEEFTQJYA`.
  After intentional share burns, redemption returned 4.9999999 test XLM
  and left one stroop at zero supply, as described under [Empty supply](../AUDIT.md#empty-supply).
  The role tests restored the original admin, owner and curator and delisted
  the market.

## Previous testnet evidence

The following records refer to the builds from before the provider refactor.

| Stripped vault WASM | Bytes | SHA-256 |
| --- | ---: | --- |
| Standard | 79,178 | `e42d54a19737466cd52ab6c04bd554de83401f1684575df89238382dfc31a91a` |
| Short timelock | 79,222 | `2b99135a616f9048e1f370aa090c62ad05e791499b70be7fc22388022db8c09e` |

[36 confirmed transactions](candidate-receipts.csv) were checked against
Horizon, including the envelope hashes. The earlier [testnet exercise](testnet.md)
covered the full 56-method ABI on an earlier build. Its two failed submissions
motivated the write reservation. The previous candidate reran the affected fee path and
the mixed-provider cycle. It did not repeat every earlier state transition.

- The [factory deployment](https://stellar.expert/explorer/testnet/tx/d06f95c6d193f5d13ad99b7967e9e9df882a194446bb9ffae6804c29d51627b8)
  created `CBXFNIJVETHQWRAJQ3EMBNY2N2NDL5BAJVYEM4RX4LWY62NL2BJV5HAE`.
  It reported 86,400 seconds. After depositing 10 XLM, three consecutive
  harvests and a protocol fee change succeeded on ledgers 6474389–6474392.
  The [withdrawal](https://stellar.expert/explorer/testnet/tx/3b1a17b12d6bf27cb04d5d8201da7940e33a410a35669ac3ef3c928581b249b0)
  returned all 10 XLM with zero remaining supply and assets.
- The short build `CA6GNQGLMRKPELHAA54AD7WAVYL2SSJ5FQV7K4F6A6UOTU6BDPOOKOVR`
  held XOXNO, Blend, isolated Precept, direct KLend and isolated KVault over
  a different KLend market. A [single redemption](https://stellar.expert/explorer/testnet/tx/98059271d24120c9c4a382ddc04cc50cbb3dea75cfe6ed062cc0348a20906957)
  paid 24.9999999 XLM on 25 XLM deposited. Both receipt balances, nested
  allowance, vault supply and assets were zero. The controller no longer
  had account 437 and its NFT owner lookup returned error 200.
- A second live cycle placed 4 of 10 XLM in XOXNO. With deposits paused and
  the absolute cap at zero, a [single full pull](https://stellar.expert/explorer/testnet/tx/522b3f9c1d625d9b3adf26aaf941c54738b5964af64c068d6be8effb951ac693)
  returned all 4 XLM without changing the fee marks, accrual timestamp or
  share supply. Account 438 cleared and the NFT owner query returned 200.
  All 23 reads succeeded after reopening and the holder redeemed all 10 XLM.
  The separate local nested test exercises an unavailable valuation.
- Local tests cover eight routes by adding three independent Precept pools.
  The controller runs natively there. No claim is made that every eight-route
  combination fits a live transaction. Stage allocator pulls when required.
