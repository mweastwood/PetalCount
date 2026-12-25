/**
 * Integration / Interop Test for the compiled Dart-to-JS bundle (`lib/index.js`).
 *
 * This script loads the compiled JavaScript output (`lib/index.js`) in Node.js,
 * intercepts the `firebase-admin` and `firebase-functions` modules, and invokes
 * all exported Cloud Functions (`checkDailyObservationsAndNotify`,
 * `triggerDailyRemindersManually`, `onCycleWriteNotifyCollaborators`) and
 * direct helpers (`getLocalTimeInfo`, `checkChartHasObservationForDate`,
 * `processDailyReminders`, `processCollaboratorFertilityNotification`,
 * `getFirebaseAdminDb`) to verify:
 * 1. `JsObject` unwrapping works across `dart2js` boundaries (`promiseToFuture`).
 * 2. Firestore `getAll(...refs)`, `set(data, { merge: true })`, `FieldValue.arrayRemove(...)`,
 *    and `where().orderBy().limit().get()` chains execute properly.
 * 3. `messaging.sendEachForMulticast` dispatches and parses `BatchResponse` accurately.
 */

const assert = require('assert');
const Module = require('module');

let currentMockDb = null;
let currentMockMessaging = null;
let verifyTokenBehavior = async (token) => ({ uid: 'user_123', email: 'test@example.com' });
let getFirestoreShouldFail = false;

const defaultMockDb = {
  id: 'default_mock_firestore_db',
  collection: (path) => ({
    doc: (id) => ({
      id: id || 'default_doc',
      get: () => Promise.resolve({ id: id || 'default_doc', exists: false, data: () => null }),
      set: () => Promise.resolve(),
      update: () => Promise.resolve(),
      delete: () => Promise.resolve(),
      collection: () => ({
        where: function () { return this; },
        orderBy: function () { return this; },
        limit: function () { return this; },
        get: () => Promise.resolve({ empty: true, size: 0, docs: [] }),
      }),
    }),
    where: function () { return this; },
    orderBy: function () { return this; },
    limit: function () { return this; },
    get: () => Promise.resolve({ empty: true, size: 0, docs: [] }),
  }),
  getAll: (...refs) => Promise.all(refs.map((r) => r.get())),
};

const defaultMockMessaging = {
  id: 'default_mock_messaging',
  sendEachForMulticast: async (msg) => ({
    successCount: (msg.tokens || []).length,
    failureCount: 0,
    responses: (msg.tokens || []).map(() => ({ success: true })),
  }),
};

const mockFieldValue = {
  delete: () => ({ __fieldValue: 'delete' }),
  arrayRemove: (...elements) => ({ __fieldValue: 'arrayRemove', elements }),
};

const mockTimestamp = {
  fromMillis: (ms) => ({ __timestampMillis: ms, toMillis: () => ms }),
};

const mockAdmin = {
  apps: [],
  getApps: function () { return this.apps; },
  initializeApp: function () {
    const app = { name: '[DEFAULT]' };
    this.apps.push(app);
    return app;
  },
  getFirestore: () => {
    if (getFirestoreShouldFail) throw new Error('Simulated getFirestore failure');
    return currentMockDb || defaultMockDb;
  },
  firestore: Object.assign(
    () => currentMockDb || defaultMockDb,
    { FieldValue: mockFieldValue, Timestamp: mockTimestamp }
  ),
  FieldValue: mockFieldValue,
  Timestamp: mockTimestamp,
  getAuth: () => ({
    verifyIdToken: (token) => verifyTokenBehavior(token),
  }),
  auth: () => ({
    verifyIdToken: (token) => verifyTokenBehavior(token),
  }),
  getMessaging: () => currentMockMessaging || defaultMockMessaging,
  messaging: () => currentMockMessaging || defaultMockMessaging,
};

const originalRequire = Module.prototype.require;
Module.prototype.require = function (id) {
  if (
    id === 'firebase-admin' ||
    id === 'firebase-admin/app' ||
    id === 'firebase-admin/firestore' ||
    id === 'firebase-admin/auth' ||
    id === 'firebase-admin/messaging'
  ) {
    return mockAdmin;
  }
  if (id === 'firebase-functions/v2/https') {
    return {
      onRequest: (opts, handler) => {
        const fn = (req, res) => handler(req, res);
        fn.__opts = opts;
        return fn;
      },
    };
  }
  if (id === 'firebase-functions/v2/scheduler') {
    return {
      onSchedule: (opts, handler) => {
        const fn = (event) => handler(event);
        fn.__opts = opts;
        return fn;
      },
    };
  }
  if (id === 'firebase-functions/v2/firestore') {
    return {
      onDocumentWritten: (docPath, handler) => {
        const fn = (event) => handler(event);
        fn.__docPath = docPath;
        return fn;
      },
    };
  }
  if (id === 'firebase-functions/logger') {
    return {
      info: () => {},
      warn: () => {},
      error: () => {},
    };
  }
  return originalRequire.apply(this, arguments);
};

const bundle = require('../lib/index.js');

function createMockRes() {
  return {
    statusCode: 200,
    body: null,
    status(code) {
      this.statusCode = code;
      return this;
    },
    json(data) {
      this.body = data;
      return this;
    },
    send(data) {
      this.body = data;
      return this;
    },
  };
}

async function runTests() {
  console.log('Running compiled JS bundle interop tests for PetalCount functions...');

  // 1. Verify all expected Cloud Functions & direct helpers are exported
  assert.strictEqual(typeof bundle.checkDailyObservationsAndNotify, 'function');
  assert.strictEqual(typeof bundle.triggerDailyRemindersManually, 'function');
  assert.strictEqual(typeof bundle.onCycleWriteNotifyCollaborators, 'function');
  assert.strictEqual(typeof bundle.getLocalTimeInfo, 'function');
  assert.strictEqual(typeof bundle.checkChartHasObservationForDate, 'function');
  assert.strictEqual(typeof bundle.processDailyReminders, 'function');
  assert.strictEqual(typeof bundle.processCollaboratorFertilityNotification, 'function');
  assert.strictEqual(typeof bundle.getFirebaseAdminDb, 'function');
  assert.strictEqual(typeof bundle.webAuthnRegisterOptions, 'function');
  assert.strictEqual(typeof bundle.webAuthnRegisterVerify, 'function');
  assert.strictEqual(typeof bundle.webAuthnAuthOptions, 'function');
  assert.strictEqual(typeof bundle.webAuthnAuthVerify, 'function');
  console.log('  ✓ All Cloud Functions and direct test helpers are exported');

  // 2. Test getLocalTimeInfo via compiled JS bundle (uses Node V8 Intl.DateTimeFormat)
  {
    const utcDate = new Date(Date.UTC(2026, 7, 21, 4, 30, 0)); // 2026-08-20 21:30 PDT
    const laInfo = bundle.getLocalTimeInfo(utcDate, 'America/Los_Angeles');
    assert.strictEqual(laInfo.hour, 21);
    assert.strictEqual(laInfo.dateKey, '2026-08-20');

    const nyDate = new Date(Date.UTC(2026, 7, 21, 1, 15, 0)); // 2026-08-20 21:15 EDT
    const nyInfo = bundle.getLocalTimeInfo(nyDate, 'America/New_York');
    assert.strictEqual(nyInfo.hour, 21);
    assert.strictEqual(nyInfo.dateKey, '2026-08-20');

    const invalidInfo = bundle.getLocalTimeInfo(utcDate, 'Invalid/Zone_Name');
    assert.strictEqual(invalidInfo.hour, laInfo.hour);
    assert.strictEqual(invalidInfo.dateKey, laInfo.dateKey);
    console.log('  ✓ getLocalTimeInfo works accurately via JS Intl.DateTimeFormat');
  }

  // 3. Test checkChartHasObservationForDate (dailyEntries map and subcollection fallback)
  {
    const mockDbWithMap = {
      collection: () => ({
        doc: () => ({
          collection: () => ({
            where: function () { return this; },
            orderBy: function () { return this; },
            limit: function () {
              return {
                get: () =>
                  Promise.resolve({
                    empty: false,
                    docs: [
                      {
                        data: () => ({
                          dailyEntries: {
                            '2026-08-20': {
                              observations: [{ id: 'obs_1' }],
                            },
                          },
                        }),
                      },
                    ],
                  }),
              };
            },
          }),
        }),
      }),
    };
    const hasObs = await bundle.checkChartHasObservationForDate(
      mockDbWithMap,
      'chart_1',
      '2026-08-20'
    );
    assert.strictEqual(hasObs, true);
    console.log('  ✓ checkChartHasObservationForDate resolves Promise across JS-Dart boundary');
  }

  // 4. Test processDailyReminders (with timezone backfill via set(..., {merge: true}), db.getAll, and FieldValue.arrayRemove)
  {
    const backfillSetCalls = [];
    const userUpdateCalls = [];
    const getAllBatches = [];

    const mockChartDoc = {
      id: 'chart_backfill_1',
      exists: true,
      ref: {
        id: 'chart_backfill_1',
        set: (data, opts) => {
          backfillSetCalls.push({ data, opts });
          return Promise.resolve();
        },
      },
      data: () => ({
        id: 'chart_backfill_1',
        userIds: ['user_1'],
        reminderEnabled: true,
      }),
    };

    const mockUserDoc = {
      id: 'user_1',
      exists: true,
      data: () => ({
        uid: 'user_1',
        timezone: 'America/New_York',
        fcmTokens: ['valid_tok', 'stale_tok'],
      }),
    };

    const mockCycleDoc = {
      data: () => ({ dailyEntries: {} }),
    };

    const mockDb = {
      collection: (colName) => {
        if (colName === 'charts') {
          return {
            get: () => Promise.resolve({ empty: false, docs: [mockChartDoc] }),
            doc: () => ({
              collection: () => ({
                where: function () { return this; },
                orderBy: function () { return this; },
                limit: () => ({
                  get: () => Promise.resolve({ empty: false, docs: [mockCycleDoc] }),
                }),
              }),
            }),
          };
        }
        if (colName === 'users') {
          return {
            doc: (uid) => ({
              id: uid,
              get: () => Promise.resolve(mockUserDoc),
              update: (data) => {
                userUpdateCalls.push(data);
                return Promise.resolve();
              },
            }),
          };
        }
        return {};
      },
      getAll: (...refs) => {
        getAllBatches.push(refs);
        return Promise.all(refs.map((r) => r.get()));
      },
    };

    const mockMessaging = {
      sendEachForMulticast: async () => ({
        successCount: 1,
        failureCount: 1,
        responses: [
          { success: true },
          {
            success: false,
            error: { code: 'messaging/registration-token-not-registered' },
          },
        ],
      }),
    };

    // 2026-08-21 01:00 UTC is 21:00 EDT in America/New_York
    const now = new Date(Date.UTC(2026, 7, 21, 1, 0, 0));
    const result = await bundle.processDailyReminders(mockDb, mockMessaging, { now });

    assert.strictEqual(result.chartsChecked, 1);
    assert.strictEqual(result.remindersSent, 1);
    assert.strictEqual(result.tokensNotified, 1);
    assert.strictEqual(getAllBatches.length, 2);
    assert.strictEqual(backfillSetCalls.length, 1);
    assert.deepStrictEqual(backfillSetCalls[0].data, { timezone: 'America/New_York' });
    assert.deepStrictEqual(backfillSetCalls[0].opts, { merge: true });
    assert.strictEqual(userUpdateCalls.length, 1);
    assert.deepStrictEqual(userUpdateCalls[0].fcmTokens, {
      __fieldValue: 'arrayRemove',
      elements: ['stale_tok'],
    });
    console.log('  ✓ processDailyReminders handles getAll, set({merge: true}), and FieldValue.arrayRemove');
  }

  // 5. Test triggerDailyRemindersManually HTTP handler (auth + query params)
  {
    process.env.NODE_ENV = 'production';
    delete process.env.FUNCTIONS_EMULATOR;
    process.env.REMINDER_TRIGGER_SECRET = 'secret_123';

    // Unauthorized request -> 401
    const unauthRes = createMockRes();
    await bundle.triggerDailyRemindersManually({ headers: {}, query: {} }, unauthRes);
    assert.strictEqual(unauthRes.statusCode, 401);
    assert.strictEqual(unauthRes.body.success, false);

    // Authorized with x-admin-secret -> 200
    currentMockDb = defaultMockDb;
    currentMockMessaging = defaultMockMessaging;
    const authRes = createMockRes();
    await bundle.triggerDailyRemindersManually(
      {
        headers: { 'x-admin-secret': 'secret_123' },
        query: { chartId: 'nonexistent_chart', targetHour: '21' },
      },
      authRes
    );
    assert.strictEqual(authRes.statusCode, 200);
    assert.strictEqual(authRes.body.success, true);
    assert.strictEqual(authRes.body.chartsChecked, 0);
    console.log('  ✓ triggerDailyRemindersManually enforces auth and returns 200/401');
  }

  // 6. Test onCycleWriteNotifyCollaborators Firestore trigger
  {
    const sentMulticasts = [];
    currentMockDb = {
      collection: (colName) => {
        if (colName === 'charts') {
          return {
            doc: () => ({
              get: () =>
                Promise.resolve({
                  exists: true,
                  data: () => ({
                    id: 'chart_collab',
                    userIds: ['user_wife', 'user_husband'],
                    notificationPreferences: {
                      fertilePatternAlerts: true,
                      partnerSupportReminders: true,
                    },
                  }),
                }),
            }),
          };
        }
        if (colName === 'users') {
          return {
            doc: (uid) => ({
              id: uid,
              get: () =>
                Promise.resolve({
                  id: uid,
                  exists: true,
                  data: () => ({
                    uid: 'user_husband',
                    role: 'husband',
                    fcmTokens: ['husband_tok_1'],
                  }),
                }),
              update: () => Promise.resolve(),
            }),
          };
        }
        return {};
      },
      getAll: (...refs) => Promise.all(refs.map((r) => r.get())),
    };
    currentMockMessaging = {
      sendEachForMulticast: async (msg) => {
        sentMulticasts.push(msg);
        return {
          successCount: 1,
          failureCount: 0,
          responses: [{ success: true }],
        };
      },
    };

    await bundle.onCycleWriteNotifyCollaborators({
      params: { chartId: 'chart_collab', cycleId: 'cycle_1' },
      data: {
        before: {
          exists: true,
          data: () => ({ id: 'cycle_1', dailyEntries: {} }),
        },
        after: {
          exists: true,
          data: () => ({
            id: 'cycle_1',
            dailyEntries: {
              '2026-06-15': {
                date: '2026-06-15',
                stampType: 'WhiteBaby',
                peakDayLabel: 'P',
                observations: [{ id: 'obs_1', userId: 'user_wife' }],
              },
            },
          }),
        },
      },
    });

    assert.strictEqual(sentMulticasts.length, 1);
    assert.strictEqual(sentMulticasts[0].notification.title, 'Peak Day Identified');
    assert.strictEqual(
      sentMulticasts[0].notification.body,
      'Partner alert: Today is marked as Peak (P) on your shared chart.'
    );
    console.log('  ✓ onCycleWriteNotifyCollaborators processes Firestore event and sends FCM push');
  }

  // 7. Test checkDailyObservationsAndNotify scheduled trigger
  {
    currentMockDb = defaultMockDb;
    currentMockMessaging = defaultMockMessaging;
    await bundle.checkDailyObservationsAndNotify({});
    console.log('  ✓ checkDailyObservationsAndNotify scheduled handler executes cleanly');
  }

  // 8. Test getFirebaseAdminDb fallback when getFirestore throws
  {
    getFirestoreShouldFail = true;
    currentMockDb = defaultMockDb;
    const rawDb = bundle.getFirebaseAdminDb();
    assert.strictEqual(rawDb.id, 'default_mock_firestore_db');
    getFirestoreShouldFail = false;
    console.log('  ✓ getFirebaseAdminDb initializes and returns Firestore instance');
  }

  // 9. Test WebAuthn RP Cloud Functions end-to-end with real Node crypto ES256 (P-256) keypair
  {
    const nodeCrypto = require('crypto');
    const store = new Map();

    function makeDocRef(fullPath) {
      const id = fullPath.split('/').pop();
      return {
        id,
        __path: fullPath,
        collection: (sub) => makeColRef(`${fullPath}/${sub}`),
        get: async () => {
          const val = store.get(fullPath);
          return {
            id,
            exists: val !== undefined,
            data: () => (val === undefined ? null : JSON.parse(JSON.stringify(val))),
          };
        },
        create: async (data) => {
          if (store.has(fullPath)) {
            const err = new Error('ALREADY_EXISTS');
            err.code = 6;
            throw err;
          }
          store.set(fullPath, JSON.parse(JSON.stringify(data)));
        },
        set: async (data, opts) => {
          if (opts && opts.merge && store.has(fullPath)) {
            store.set(fullPath, { ...store.get(fullPath), ...data });
          } else {
            store.set(fullPath, JSON.parse(JSON.stringify(data)));
          }
        },
        update: async (data) => {
          if (!store.has(fullPath)) throw new Error('NOT_FOUND');
          store.set(fullPath, { ...store.get(fullPath), ...data });
        },
        delete: async () => {
          store.delete(fullPath);
        },
      };
    }

    function makeColRef(colPath) {
      return {
        doc: (id) => makeDocRef(`${colPath}/${id}`),
        get: async () => {
          const prefix = `${colPath}/`;
          const docs = [];
          for (const [k, v] of store.entries()) {
            if (k.startsWith(prefix) && !k.slice(prefix.length).includes('/')) {
              const id = k.slice(prefix.length);
              docs.push({
                id,
                exists: true,
                data: () => JSON.parse(JSON.stringify(v)),
              });
            }
          }
          return { empty: docs.length === 0, size: docs.length, docs };
        },
      };
    }

    currentMockDb = {
      collection: (path) => makeColRef(path),
      runTransaction: async (fn) => {
        const tx = {
          get: (ref) => ref.get(),
          set: (ref, data) => {
            store.set(ref.__path, JSON.parse(JSON.stringify(data)));
          },
          delete: (ref) => {
            store.delete(ref.__path);
          },
        };
        return await fn(tx);
      },
    };
    verifyTokenBehavior = async (token) => {
      if (token !== 'valid_webauthn_token') throw new Error('Invalid token');
      return { uid: 'uid_webauthn_1', email: 'webauthn@example.com' };
    };

    const toB64Url = (buf) =>
      Buffer.from(buf).toString('base64').replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');

    // Minimal CBOR encoder for test attestationObject
    function encodeCbor(val) {
      const parts = [];
      const writeHeader = (major, len) => {
        const p = major << 5;
        if (len < 24) parts.push(Buffer.from([p | len]));
        else if (len < 256) parts.push(Buffer.from([p | 24, len]));
        else parts.push(Buffer.from([p | 25, (len >> 8) & 0xff, len & 0xff]));
      };
      if (typeof val === 'number') {
        if (val >= 0) writeHeader(0, val);
        else writeHeader(1, -1 - val);
      } else if (Buffer.isBuffer(val)) {
        writeHeader(2, val.length);
        parts.push(val);
      } else if (typeof val === 'string') {
        const b = Buffer.from(val, 'utf8');
        writeHeader(3, b.length);
        parts.push(b);
      } else if (val instanceof Map) {
        writeHeader(5, val.size);
        for (const [k, v] of val.entries()) {
          parts.push(encodeCbor(k), encodeCbor(v));
        }
      } else if (val && typeof val === 'object') {
        const entries = Object.entries(val);
        writeHeader(5, entries.length);
        for (const [k, v] of entries) {
          parts.push(encodeCbor(k), encodeCbor(v));
        }
      }
      return Buffer.concat(parts);
    }

    const { publicKey, privateKey } = nodeCrypto.generateKeyPairSync('ec', {
      namedCurve: 'P-256',
    });
    const jwk = publicKey.export({ format: 'jwk' });
    const xBuf = Buffer.from(jwk.x, 'base64url');
    const yBuf = Buffer.from(jwk.y, 'base64url');
    const coseMap = new Map([
      [1, 2],
      [3, -7],
      [-1, 1],
      [-2, xBuf],
      [-3, yBuf],
    ]);
    const rpId = 'petal-count-dev.web.app';
    const rpIdHash = nodeCrypto.createHash('sha256').update(rpId).digest();
    const credIdBuf = nodeCrypto.randomBytes(32);
    const credId = toB64Url(credIdBuf);

    // 9a. Register options
    const regOptRes = createMockRes();
    await bundle.webAuthnRegisterOptions(
      {
        method: 'POST',
        headers: { authorization: 'Bearer valid_webauthn_token' },
        body: { rpId },
      },
      regOptRes
    );
    assert.strictEqual(regOptRes.statusCode, 200);
    assert.strictEqual(regOptRes.body.success, true);
    const { challengeId: regChallengeId, prfSalt } = regOptRes.body;
    const regChallenge = regOptRes.body.options.challenge;

    // 9b. Register verify
    const regClientData = Buffer.from(
      JSON.stringify({
        type: 'webauthn.create',
        challenge: regChallenge,
        origin: `https://${rpId}`,
      })
    );
    const regAuthData = Buffer.concat([
      rpIdHash,
      Buffer.from([0x45, 0, 0, 0, 0]), // UP | UV | AT, signCount=0
      Buffer.alloc(16),
      Buffer.from([(credIdBuf.length >> 8) & 0xff, credIdBuf.length & 0xff]),
      credIdBuf,
      encodeCbor(coseMap),
    ]);
    const attObj = encodeCbor({ fmt: 'none', attStmt: {}, authData: regAuthData });

    const regVerifyRes = createMockRes();
    await bundle.webAuthnRegisterVerify(
      {
        method: 'POST',
        headers: { authorization: 'Bearer valid_webauthn_token' },
        body: {
          challengeId: regChallengeId,
          prfEnabled: true,
          credential: {
            id: credId,
            rawId: credId,
            response: {
              clientDataJSON: toB64Url(regClientData),
              attestationObject: toB64Url(attObj),
              transports: ['internal'],
            },
          },
        },
      },
      regVerifyRes
    );
    assert.strictEqual(regVerifyRes.statusCode, 200);
    assert.strictEqual(regVerifyRes.body.verified, true);
    assert.strictEqual(regVerifyRes.body.prfSalt, prfSalt);

    // 9c. Auth options
    const authOptRes = createMockRes();
    await bundle.webAuthnAuthOptions(
      {
        method: 'POST',
        headers: { authorization: 'Bearer valid_webauthn_token' },
        body: { rpId },
      },
      authOptRes
    );
    assert.strictEqual(authOptRes.statusCode, 200);
    assert.strictEqual(authOptRes.body.prfSalt, prfSalt);
    const authChallengeId = authOptRes.body.challengeId;
    const authChallenge = authOptRes.body.options.challenge;

    // 9d. Auth verify with real ES256 DER signature
    const authClientData = Buffer.from(
      JSON.stringify({
        type: 'webauthn.get',
        challenge: authChallenge,
        origin: `https://${rpId}`,
      })
    );
    const authData = Buffer.concat([
      rpIdHash,
      Buffer.from([0x05, 0, 0, 0, 1]), // UP | UV, signCount=1
    ]);
    const clientDataHash = nodeCrypto.createHash('sha256').update(authClientData).digest();
    const signedData = Buffer.concat([authData, clientDataHash]);
    const signature = nodeCrypto.sign('sha256', signedData, privateKey);

    const authVerifyRes = createMockRes();
    await bundle.webAuthnAuthVerify(
      {
        method: 'POST',
        headers: { authorization: 'Bearer valid_webauthn_token' },
        body: {
          challengeId: authChallengeId,
          credential: {
            id: credId,
            rawId: credId,
            response: {
              clientDataJSON: toB64Url(authClientData),
              authenticatorData: toB64Url(authData),
              signature: toB64Url(signature),
            },
          },
        },
      },
      authVerifyRes
    );
    assert.strictEqual(authVerifyRes.statusCode, 200);
    assert.strictEqual(authVerifyRes.body.verified, true);
    assert.strictEqual(authVerifyRes.body.credentialId, credId);

    // 9e. Replaying consumed auth challenge via runTransaction must fail with 400
    const replayRes = createMockRes();
    await bundle.webAuthnAuthVerify(
      {
        method: 'POST',
        headers: { authorization: 'Bearer valid_webauthn_token' },
        body: {
          challengeId: authChallengeId,
          credential: {
            id: credId,
            rawId: credId,
            response: {
              clientDataJSON: toB64Url(authClientData),
              authenticatorData: toB64Url(authData),
              signature: toB64Url(signature),
            },
          },
        },
      },
      replayRes
    );
    assert.strictEqual(replayRes.statusCode, 400);
    assert.strictEqual(replayRes.body.code, 'challenge_not_found');

    // 9f. RS256 (RSA-2048) registration & assertion via Node crypto
    const rsaKeys = nodeCrypto.generateKeyPairSync('rsa', { modulusLength: 2048 });
    const rsaJwk = rsaKeys.publicKey.export({ format: 'jwk' });
    const rsaCose = new Map([
      [1, 3],
      [3, -257],
      [-1, Buffer.from(rsaJwk.n, 'base64url')],
      [-2, Buffer.from(rsaJwk.e, 'base64url')],
    ]);
    const rsaCredBuf = nodeCrypto.randomBytes(32);
    const rsaCredId = toB64Url(rsaCredBuf);
    const rsaRegOptRes = createMockRes();
    await bundle.webAuthnRegisterOptions(
      {
        method: 'POST',
        headers: { authorization: 'Bearer valid_webauthn_token' },
        body: { rpId },
      },
      rsaRegOptRes
    );
    assert.strictEqual(rsaRegOptRes.statusCode, 200);
    const rsaRegCd = Buffer.from(
      JSON.stringify({
        type: 'webauthn.create',
        challenge: rsaRegOptRes.body.options.challenge,
        origin: `https://${rpId}`,
      })
    );
    const rsaRegAd = Buffer.concat([
      rpIdHash,
      Buffer.from([0x45, 0, 0, 0, 0]),
      Buffer.alloc(16),
      Buffer.from([(rsaCredBuf.length >> 8) & 0xff, rsaCredBuf.length & 0xff]),
      rsaCredBuf,
      encodeCbor(rsaCose),
    ]);
    const rsaRegVerifyRes = createMockRes();
    await bundle.webAuthnRegisterVerify(
      {
        method: 'POST',
        headers: { authorization: 'Bearer valid_webauthn_token' },
        body: {
          challengeId: rsaRegOptRes.body.challengeId,
          prfEnabled: true,
          credential: {
            id: rsaCredId,
            rawId: rsaCredId,
            response: {
              clientDataJSON: toB64Url(rsaRegCd),
              attestationObject: toB64Url(encodeCbor({ fmt: 'none', attStmt: {}, authData: rsaRegAd })),
            },
          },
        },
      },
      rsaRegVerifyRes
    );
    assert.strictEqual(rsaRegVerifyRes.statusCode, 200);

    const rsaAuthOptRes = createMockRes();
    await bundle.webAuthnAuthOptions(
      {
        method: 'POST',
        headers: { authorization: 'Bearer valid_webauthn_token' },
        body: { rpId, credentialId: rsaCredId },
      },
      rsaAuthOptRes
    );
    assert.strictEqual(rsaAuthOptRes.statusCode, 200);
    const rsaAuthCd = Buffer.from(
      JSON.stringify({
        type: 'webauthn.get',
        challenge: rsaAuthOptRes.body.options.challenge,
        origin: `https://${rpId}`,
      })
    );
    const rsaAuthAd = Buffer.concat([rpIdHash, Buffer.from([0x05, 0, 0, 0, 1])]);
    const rsaSigned = Buffer.concat([
      rsaAuthAd,
      nodeCrypto.createHash('sha256').update(rsaAuthCd).digest(),
    ]);
    const rsaSig = nodeCrypto.sign('sha256', rsaSigned, rsaKeys.privateKey);
    const rsaAuthVerifyRes = createMockRes();
    await bundle.webAuthnAuthVerify(
      {
        method: 'POST',
        headers: { authorization: 'Bearer valid_webauthn_token' },
        body: {
          challengeId: rsaAuthOptRes.body.challengeId,
          credential: {
            id: rsaCredId,
            rawId: rsaCredId,
            response: {
              clientDataJSON: toB64Url(rsaAuthCd),
              authenticatorData: toB64Url(rsaAuthAd),
              signature: toB64Url(rsaSig),
            },
          },
        },
      },
      rsaAuthVerifyRes
    );
    assert.strictEqual(rsaAuthVerifyRes.statusCode, 200);
    assert.strictEqual(rsaAuthVerifyRes.body.verified, true);

    // 9g. EdDSA (Ed25519) registration & assertion via Node crypto
    const edKeys = nodeCrypto.generateKeyPairSync('ed25519');
    const edJwk = edKeys.publicKey.export({ format: 'jwk' });
    const edCose = new Map([
      [1, 1],
      [3, -8],
      [-1, 6],
      [-2, Buffer.from(edJwk.x, 'base64url')],
    ]);
    const edCredBuf = nodeCrypto.randomBytes(32);
    const edCredId = toB64Url(edCredBuf);
    const edRegOptRes = createMockRes();
    await bundle.webAuthnRegisterOptions(
      {
        method: 'POST',
        headers: { authorization: 'Bearer valid_webauthn_token' },
        body: { rpId },
      },
      edRegOptRes
    );
    const edRegCd = Buffer.from(
      JSON.stringify({
        type: 'webauthn.create',
        challenge: edRegOptRes.body.options.challenge,
        origin: `https://${rpId}`,
      })
    );
    const edRegAd = Buffer.concat([
      rpIdHash,
      Buffer.from([0x45, 0, 0, 0, 0]),
      Buffer.alloc(16),
      Buffer.from([(edCredBuf.length >> 8) & 0xff, edCredBuf.length & 0xff]),
      edCredBuf,
      encodeCbor(edCose),
    ]);
    const edRegVerifyRes = createMockRes();
    await bundle.webAuthnRegisterVerify(
      {
        method: 'POST',
        headers: { authorization: 'Bearer valid_webauthn_token' },
        body: {
          challengeId: edRegOptRes.body.challengeId,
          prfEnabled: true,
          credential: {
            id: edCredId,
            rawId: edCredId,
            response: {
              clientDataJSON: toB64Url(edRegCd),
              attestationObject: toB64Url(encodeCbor({ fmt: 'none', attStmt: {}, authData: edRegAd })),
            },
          },
        },
      },
      edRegVerifyRes
    );
    assert.strictEqual(edRegVerifyRes.statusCode, 200);

    const edAuthOptRes = createMockRes();
    await bundle.webAuthnAuthOptions(
      {
        method: 'POST',
        headers: { authorization: 'Bearer valid_webauthn_token' },
        body: { rpId, credentialId: edCredId },
      },
      edAuthOptRes
    );
    const edAuthCd = Buffer.from(
      JSON.stringify({
        type: 'webauthn.get',
        challenge: edAuthOptRes.body.options.challenge,
        origin: `https://${rpId}`,
      })
    );
    const edAuthAd = Buffer.concat([rpIdHash, Buffer.from([0x05, 0, 0, 0, 1])]);
    const edSigned = Buffer.concat([
      edAuthAd,
      nodeCrypto.createHash('sha256').update(edAuthCd).digest(),
    ]);
    const edSig = nodeCrypto.sign(null, edSigned, edKeys.privateKey);
    const edAuthVerifyRes = createMockRes();
    await bundle.webAuthnAuthVerify(
      {
        method: 'POST',
        headers: { authorization: 'Bearer valid_webauthn_token' },
        body: {
          challengeId: edAuthOptRes.body.challengeId,
          credential: {
            id: edCredId,
            rawId: edCredId,
            response: {
              clientDataJSON: toB64Url(edAuthCd),
              authenticatorData: toB64Url(edAuthAd),
              signature: toB64Url(edSig),
            },
          },
        },
      },
      edAuthVerifyRes
    );
    assert.strictEqual(edAuthVerifyRes.statusCode, 200);
    assert.strictEqual(edAuthVerifyRes.body.verified, true);

    console.log('  ✓ WebAuthn RP endpoints verify real ES256, RS256, and EdDSA via Node crypto + atomic challenge replay protection');
  }

  console.log('All PetalCount bundle interop tests passed!');
}

runTests().catch((err) => {
  console.error('Bundle interop test failed:', err);
  process.exit(1);
});
