/**
 * Unit tests for the self-hosted `app/web/passkeys_bundle.js` WebAuthn PRF bridge.
 * Runs in Node.js via vm sandbox mocking `window` and `navigator.credentials`.
 */
const assert = require('assert');
const fs = require('fs');
const path = require('path');
const vm = require('vm');

const bundlePath = path.resolve(__dirname, '../../app/web/passkeys_bundle.js');
const bundleSource = fs.readFileSync(bundlePath, 'utf8');

function createSandbox(credentialsImpl) {
  const sandbox = {
    window: {
      PublicKeyCredential: {
        isUserVerifyingPlatformAuthenticatorAvailable: async () => true,
        isConditionalMediationAvailable: async () => true,
      },
    },
    navigator: {
      credentials: credentialsImpl,
    },
    AbortController,
    DOMException,
    atob,
    btoa,
    Uint8Array,
    ArrayBuffer,
    DataView,
    console,
  };
  vm.createContext(sandbox);
  vm.runInContext(bundleSource, sandbox);
  return sandbox.PasskeyAuthenticator;
}

async function runTests() {
  console.log('Running passkeys_bundle.js unit tests...');

  // 1. Register omits null optional fields, strips empty transports, and round-trips PRF output + sliced ArrayBufferView
  {
    let capturedReq = null;
    const auth = createSandbox({
      create: async (req) => {
        capturedReq = req;
        // Backing buffer with offset to verify ArrayBufferView byteOffset handling
        const backing = new Uint8Array([99, 99, 1, 2, 3, 4, 88, 88]);
        const slicedView = new DataView(backing.buffer, 2, 4);
        return {
          id: 'cred_1',
          rawId: new Uint8Array([10, 20, 30]).buffer,
          type: 'public-key',
          response: {
            clientDataJSON: new Uint8Array([123, 125]).buffer,
            attestationObject: slicedView,
            getTransports: () => {
              throw new Error('getTransports unsupported');
            },
          },
          getClientExtensionResults: () => ({
            prf: {
              enabled: true,
              results: { first: new Uint8Array(32).fill(7).buffer },
            },
          }),
        };
      },
    });

    const resStr = await auth.register(
      JSON.stringify({
        publicKey: {
          rp: { id: 'petal-count-dev.web.app', name: 'PetalCount' },
          user: { id: 'dWlkXzE', name: 'alice@example.com', displayName: 'Alice' },
          challenge: 'Y2hhbGxlbmdl',
          pubKeyCredParams: [{ type: 'public-key', alg: -7 }],
          timeout: null,
          attestation: null,
          authenticatorSelection: null,
          excludeCredentials: [{ type: 'public-key', id: 'Y3JlZF9vbGQ', transports: [] }],
          extensions: { prf: { eval: { first: 'c2FsdA' } } },
        },
      })
    );

    // Null fields omitted instead of passed to WebIDL
    assert.strictEqual('timeout' in capturedReq.publicKey, false);
    assert.strictEqual('attestation' in capturedReq.publicKey, false);
    assert.strictEqual('authenticatorSelection' in capturedReq.publicKey, false);
    assert.strictEqual('transports' in capturedReq.publicKey.excludeCredentials[0], false);
    assert.ok(capturedReq.publicKey.extensions.prf.eval.first instanceof ArrayBuffer);

    const parsed = JSON.parse(resStr);
    assert.strictEqual(parsed.id, 'cred_1');
    assert.deepStrictEqual(parsed.response.transports, []);
    // Verify sliced DataView only encoded bytes [1, 2, 3, 4] (AQIDBA), not surrounding 99/88
    assert.strictEqual(parsed.response.attestationObject, 'AQIDBA');
    assert.strictEqual(parsed.clientExtensionResults.prf.enabled, true);
    assert.strictEqual(typeof parsed.clientExtensionResults.prf.results.first, 'string');
    console.log('  ✓ register() omits null fields, strips empty transports, slices views, and bridges PRF');
  }

  // 2. login() handles ABORTED_BY_USER, AbortError DOMException, null credential, and evalByCredential
  {
    let capturedGetReq = null;
    const auth = createSandbox({
      get: async (req) => {
        capturedGetReq = req;
        return new Promise((_, reject) => {
          req.signal.addEventListener('abort', () => reject(req.signal.reason));
        });
      },
    });

    const loginPromise = auth.login(
      JSON.stringify({
        publicKey: {
          challenge: 'Y2hhbGxlbmdl',
          rpId: null,
          timeout: null,
          userVerification: null,
          allowCredentials: [{ type: 'public-key', id: 'Y3JlZF8x', transports: [] }],
          extensions: { prf: { evalByCredential: { cred_1: { first: 'c2FsdDE' } } } },
        },
      })
    );
    auth.cancelCurrentAuthenticatorOperation();

    await assert.rejects(loginPromise, (errStr) => {
      const parsed = JSON.parse(errStr);
      assert.strictEqual(parsed.code, 'cancelled');
      return true;
    });
    assert.strictEqual('rpId' in capturedGetReq.publicKey, false);
    assert.strictEqual('timeout' in capturedGetReq.publicKey, false);
    assert.strictEqual('userVerification' in capturedGetReq.publicKey, false);
    assert.ok(capturedGetReq.publicKey.extensions.prf.evalByCredential.cred_1.first instanceof ArrayBuffer);
    console.log('  ✓ login() maps ABORTED_BY_USER to cancelled, omits null fields, and bridges evalByCredential');
  }

  // 3. null credential resolution returns cancelled (register) and no-credentials-available (login)
  {
    const auth = createSandbox({
      create: async () => null,
      get: async () => null,
    });
    await assert.rejects(
      auth.register(
        JSON.stringify({
          publicKey: {
            rp: { id: 'petal-count-dev.web.app', name: 'PetalCount' },
            user: { id: 'dWlk', name: 'a', displayName: 'a' },
            challenge: 'Y2hhbA',
            pubKeyCredParams: [{ type: 'public-key', alg: -7 }],
          },
        })
      ),
      (errStr) => JSON.parse(errStr).code === 'cancelled'
    );
    await assert.rejects(
      auth.login(JSON.stringify({ publicKey: { challenge: 'Y2hhbA' } })),
      (errStr) => JSON.parse(errStr).code === 'no-credentials-available'
    );
    console.log('  ✓ null credential resolution handled cleanly in register() and login()');
  }

  // 4. Safari AbortError DOMException maps to cancelled
  {
    const auth = createSandbox({
      get: async () => {
        throw new DOMException('Aborted', 'AbortError');
      },
    });
    await assert.rejects(
      auth.login(JSON.stringify({ publicKey: { challenge: 'Y2hhbA' } })),
      (errStr) => JSON.parse(errStr).code === 'cancelled'
    );
    console.log('  ✓ DOMException AbortError maps to cancelled');
  }

  console.log('All passkeys_bundle.js unit tests passed!');
}

runTests().catch((err) => {
  console.error('passkeys_bundle.js test failed:', err);
  process.exit(1);
});
