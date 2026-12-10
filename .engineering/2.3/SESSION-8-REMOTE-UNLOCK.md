# Session 8: Biometric-assisted Mac unlock from a paired device (feasibility and threat model)

Status: research and design only. Nothing is implemented. No credential or unlock path may be
built until a separate security review is done and the owner approves it.

## Goal and non-goals

**Goal.** A person with a paired iPhone, iPad or Android device unlocks their own Mac's locked session with Face ID, Touch ID or a strong fingerprint on that device.

**Non-goals (hard limits):**
- No FileVault or pre-boot unlock, no pre-login access, and no recovery after a restart.
- No storing, sending or typing of the Mac's password.
- No keyboard injection into loginwindow and no capture of login credentials.
- No authorization-database edits, no privileged helpers and no private APIs.
- No PIN or passcode fallback that the person did not choose on the Mac.

## Supported macOS mechanisms

| Mechanism | Third-party? | Fit |
|---|---|---|
| Apple Watch Auto Unlock | Apple only | None |
| Typing the password remotely | — | Forbidden |
| Authorization plugin (SecurityAgentPlugin) | Needs an authorization-database edit and a privileged install | Forbidden |
| **CryptoTokenKit token extension + smart-card login** | Yes: an app-embedded `TKTokenDriver` extension, paired to a user with `sc_auth pair` (admin) | Only candidate |

### CryptoTokenKit route

macOS can unlock a user's login session and screensaver with a smart-card identity paired to that account.

A persistent token extension can present an identity whose private key is not on the Mac: the token's sign operation forwards the Mac's challenge to the paired device.
- iOS: the key is in the Secure Enclave, behind `SecAccessControl` `.biometryCurrentSet`.
- Android: the key is in StrongBox or the TEE, with `setUserAuthenticationRequired` and `BIOMETRIC_STRONG` only.

The device signs only after a fresh biometric match. Biometric success is never sent as a claim: the Mac verifies a signature against the public key enrolled at pairing time.

**Unknowns.** Each needs a prototype on a test Mac, never the owner's daily machine:
1. Whether loginwindow and the screensaver use a persistent (software-backed) token at all, or only reader-backed cards.
2. Whether a token can satisfy unlock without the smart-card PIN prompt. If a PIN is always required, the person types it on the Mac, which defeats the purpose. Entering it remotely would be keyboard injection, so that is out.
3. Whether the extension runs in the loginwindow context and can reach the network to contact the device. It may need the existing paired channel to stay up while the session is locked.
4. Enrollment: `sc_auth pair` needs an admin and Terminal, which is a support burden; whether there is a supported UI path.
5. App Store and notarization acceptance of a token extension with this behaviour.

If unknown 1 or 2 resolves badly, the feature is not feasible within the limits above. Record that and stop.

## Threat model (if the prototype says feasible)

- **Assets:** the unlocked user session and everything it can reach.
- **Stolen unlocked phone:** each unlock needs a fresh biometric match (`biometryCurrentSet`; on Android, `setUserAuthenticationValidityDurationSeconds(0)` or per-use auth). There is no passcode fallback. A new fingerprint or face enrolled on the device invalidates the key.
- **Coerced biometric:** this is the same exposure as Touch ID on the Mac. Offer a per-device switch that is off by default, and show an unlock notice and history on the Mac.
- **Network attacker or replay:** the Mac's challenge carries a nonce bound to the paired TLS session (exporter value) and to the lock instance, and expires in seconds. The signature covers the Mac's identity, the device's identity and the nonce.
- **Malicious paired peer:** enrollment is per device and approved on the Mac by its user. A pairing alone grants nothing. Unpairing or Forget revokes enrollment, and so does a pin change.
- **Message forgery:** only a valid signature from the enrolled key counts. A "biometric OK" message is never trusted.
- **Downgrade:** with no capability, nothing happens. The Mac never falls back to another unlock method.
- **Rate limiting and audit:** cap attempts per minute and lock out after failures. Every unlock is logged locally without secrets.

## Platform notes

- **Face ID / Touch ID:** use `LAContext` with `.deviceOwnerAuthenticationWithBiometrics` (never `.deviceOwnerAuthentication`, which falls back to the passcode).
- **Android:** Keystore key with BiometricPrompt `BIOMETRIC_STRONG` only and `setInvalidatedByBiometricEnrollment(true)`. Check key attestation at enrollment.

## Next step

Before any code: a 1-day prototype of unknowns 1–3 on a spare macOS 26 install, then an independent security review. Both need the owner's separate approval.
