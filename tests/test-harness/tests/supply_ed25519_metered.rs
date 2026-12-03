use ed25519_dalek::{Signer, SigningKey};
use soroban_env_host::{xdr::ContractCostType, Env as HostEnv};
use soroban_sdk::{xdr::ScErrorCode, xdr::ScErrorType, Bytes, Env, Error};

#[test]
fn supply_auth_native_ed25519_charges_each_reached_stage() {
    let env = Env::default();
    let host = env.host();
    let signing_key = SigningKey::from_bytes(&[7; 32]);
    let message = [42; 32];
    let key = Bytes::from_slice(&env, signing_key.verifying_key().as_bytes()).to_object();
    let payload = Bytes::from_slice(&env, &message).to_object();
    let signature = Bytes::from_slice(&env, &signing_key.sign(&message).to_bytes()).to_object();
    let short = Bytes::from_slice(&env, &[0; 63]).to_object();
    let invalid_key = Bytes::from_slice(&env, &[0; 31]).to_object();
    let budget = host.budget_cloned();
    let expected = [
        (ContractCostType::VisitObject, None),
        (ContractCostType::VisitObject, None),
        (ContractCostType::VisitObject, None),
        (ContractCostType::VisitObject, None),
        (ContractCostType::ComputeEd25519PubKey, None),
        (ContractCostType::VisitObject, None),
        (ContractCostType::MemCpy, Some(64)),
        (ContractCostType::VisitObject, None),
        (ContractCostType::VerifyEd25519Sig, Some(32)),
    ];
    let check_trackers = |prefix: &[(ContractCostType, Option<u64>)]| {
        for kind in [
            ContractCostType::VisitObject,
            ContractCostType::ComputeEd25519PubKey,
            ContractCostType::MemCpy,
            ContractCostType::VerifyEd25519Sig,
        ] {
            let passed = prefix.iter().filter(|(observed, _)| *observed == kind);
            let tracker = budget.get_tracker(kind).unwrap();
            assert_eq!(
                tracker.iterations,
                passed.clone().count() as u64,
                "{kind:?}"
            );
            if let Some(inputs) = tracker.inputs {
                assert_eq!(
                    inputs,
                    passed.filter_map(|(_, input)| *input).sum::<u64>(),
                    "{kind:?}"
                );
            }
        }
    };
    budget.reset_limits(u64::MAX, u64::MAX).unwrap();
    host.verify_sig_ed25519(key, payload, signature).unwrap();
    check_trackers(&expected);

    // Every stage has nonzero CPU cost on the pinned Host schedule.
    for cut in 0..expected.len() {
        budget.reset_limits(u64::MAX, u64::MAX).unwrap();
        for (kind, input) in &expected[..cut] {
            host.charge_budget(*kind, *input).unwrap();
        }
        let limit = budget.get_cpu_insns_consumed().unwrap();
        budget.reset_limits(limit, u64::MAX).unwrap();
        let error = host
            .verify_sig_ed25519(key, payload, signature)
            .unwrap_err();
        assert_eq!(
            error.error,
            Error::from_type_and_code(ScErrorType::Budget, ScErrorCode::ExceededLimit)
        );
        check_trackers(&expected[..=cut]);
    }

    budget.reset_limits(u64::MAX, u64::MAX).unwrap();
    assert_eq!(
        host.verify_sig_ed25519(invalid_key, payload, short)
            .unwrap_err()
            .error,
        Error::from_type_and_code(ScErrorType::Crypto, ScErrorCode::InvalidInput)
    );
    check_trackers(&expected[..5]);

    budget.reset_limits(u64::MAX, u64::MAX).unwrap();
    assert_eq!(
        host.verify_sig_ed25519(key, payload, short)
            .unwrap_err()
            .error,
        Error::from_type_and_code(ScErrorType::Object, ScErrorCode::UnexpectedSize)
    );
    check_trackers(&expected[..6]);
}
