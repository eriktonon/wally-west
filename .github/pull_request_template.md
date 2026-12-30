## Summary

- Describe what changed and why.

## Verification Checklist

- [ ] `mix format --check-formatted` and `MIX_ENV=test mix test --warnings-as-errors` pass
- [ ] `mix sobelow --config` and C11 / JS syntax checks pass
- [ ] No secrets, private IPs, or `.env` files introduced
- [ ] Bilingual documentation (`EN` and `PT-BR`) updated if user-facing behavior or env vars changed
