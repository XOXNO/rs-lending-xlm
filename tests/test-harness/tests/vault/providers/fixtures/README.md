# Vault provider fixtures

These are unmodified public Stellar contract executables retrieved on 2026-12-27.
The tests use the code on a fresh local ledger with independent state. No network
or signing key is needed. The KLend and KVault names follow their on-chain
receipt metadata. The testnet deployment is experimental.

| File | Network | Source contract |
| --- | --- | --- |
| kltest.wasm | testnet | `CAVZBJSSENTMZJW3K2PR66FTBPJTZBPRGO3PDFOVJYMHITFHTPKFCKYP` |
| klct.wasm | testnet | `CAOCYHTV2KH76QHZTLEPLCMXER5G3UDDPWR3EY3W3VTB5RJ2SD2W6MJL` |
| kvtest.wasm | testnet | `CBWWOD7LJYKMEUDB7BZ7S3WECM6I74IMXPWPNAVC6XFPLAX6VXQB6ZXH` |
| klcomposer.wasm | testnet | `CDG7FHMMJZR2LC5U4JJM3QZ6WJ57VMLTDWHH4B4ZZUSFJZGBHGQ5FFAT` |
| preceptmain.wasm | mainnet | `CAQUAPB65UWMBBXGLANN7PCJ5XI6W2RKNMP6EAD3BIWD2RYEU6G755NZ` |

Run `sha256sum -c SHA256SUMS` here to check the fixtures. To compare a deployment
with a saved fixture use `stellar contract fetch --network NETWORK --id CONTRACT -o /tmp/pool.wasm`
and compare the hashes. Testnet resets and upgrades can change what is available.

The [tests](../deployed.rs) supply a seven-decimal token as the decimals-only
oracle on the Precept setup path. The local mock backstop answers the activation
check. Neither fixture prices loans. The KLend market uses the reserve
configuration shape from the testnet deployment and tests accrued rewards.
