/* Self-hosted WebAuthn Passkeys + PRF bridge for passkeys_web (^2.11.0).
 * Vendored locally so the web app never loads authentication JS from a third-party CDN.
 * Exposes window.PasskeyAuthenticator matching passkeys_web/lib/interop.dart.
 */
var PasskeyAuthenticator = (function (exports) {
  'use strict';

  const ABORTED_BY_USER = 'operation aborted by user.';

  function base64urlToBuffer(base64url) {
    const padded = base64url
      .replace(/-/g, '+')
      .replace(/_/g, '/')
      .padEnd(Math.ceil(base64url.length / 4) * 4, '=');
    const binary = atob(padded);
    const bytes = new Uint8Array(binary.length);
    for (let i = 0; i < binary.length; i++) {
      bytes[i] = binary.charCodeAt(i);
    }
    return bytes.buffer;
  }

  function bufferToBase64url(buffer) {
    const bytes = buffer instanceof Uint8Array
      ? buffer
      : new Uint8Array(buffer instanceof ArrayBuffer ? buffer : buffer.buffer);
    let binary = '';
    for (let i = 0; i < bytes.length; i++) {
      binary += String.fromCharCode(bytes[i]);
    }
    return btoa(binary).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
  }

  function createRequestFromJSON(typedParams) {
    const pk = typedParams.publicKey;
    const publicKey = {
      rp: pk.rp,
      user: {
        id: base64urlToBuffer(pk.user.id),
        name: pk.user.name,
        displayName: pk.user.displayName,
      },
      challenge: base64urlToBuffer(pk.challenge),
      pubKeyCredParams: pk.pubKeyCredParams,
    };
    if (pk.timeout !== undefined) publicKey.timeout = pk.timeout;
    if (pk.authenticatorSelection !== undefined) {
      publicKey.authenticatorSelection = pk.authenticatorSelection;
    }
    if (pk.attestation !== undefined) publicKey.attestation = pk.attestation;
    if (Array.isArray(pk.excludeCredentials)) {
      publicKey.excludeCredentials = pk.excludeCredentials.map((cred) => ({
        ...cred,
        id: base64urlToBuffer(cred.id),
      }));
    }
    const req = { publicKey };
    if (typedParams.signal) req.signal = typedParams.signal;
    return req;
  }

  function createResponseToJSON(credential) {
    const response = credential.response;
    const transports = typeof response.getTransports === 'function'
      ? response.getTransports()
      : [];
    const out = {
      id: credential.id,
      rawId: bufferToBase64url(credential.rawId),
      type: credential.type,
      response: {
        clientDataJSON: bufferToBase64url(response.clientDataJSON),
        attestationObject: bufferToBase64url(response.attestationObject),
        transports: transports,
      },
      clientExtensionResults: {},
    };
    if (credential.authenticatorAttachment) {
      out.authenticatorAttachment = credential.authenticatorAttachment;
    }
    return out;
  }

  function getRequestFromJSON(typedParams) {
    const pk = typedParams.publicKey;
    const publicKey = {
      challenge: base64urlToBuffer(pk.challenge),
    };
    if (pk.timeout !== undefined) publicKey.timeout = pk.timeout;
    if (pk.rpId !== undefined) publicKey.rpId = pk.rpId;
    if (pk.userVerification !== undefined) {
      publicKey.userVerification = pk.userVerification;
    }
    if (Array.isArray(pk.allowCredentials)) {
      publicKey.allowCredentials = pk.allowCredentials.map((cred) => ({
        ...cred,
        id: base64urlToBuffer(cred.id),
      }));
    }
    const req = { publicKey };
    if (typedParams.mediation !== undefined) req.mediation = typedParams.mediation;
    if (typedParams.signal) req.signal = typedParams.signal;
    return req;
  }

  function getResponseToJSON(credential) {
    const response = credential.response;
    const out = {
      id: credential.id,
      rawId: bufferToBase64url(credential.rawId),
      type: credential.type,
      response: {
        clientDataJSON: bufferToBase64url(response.clientDataJSON),
        authenticatorData: bufferToBase64url(response.authenticatorData),
        signature: bufferToBase64url(response.signature),
        userHandle: response.userHandle
          ? bufferToBase64url(response.userHandle)
          : null,
      },
      clientExtensionResults: {},
    };
    if (credential.authenticatorAttachment) {
      out.authenticatorAttachment = credential.authenticatorAttachment;
    }
    return out;
  }

  function applyPrfInput(publicKey, extensions) {
    const evalInput = extensions && extensions.prf && extensions.prf.eval;
    if (!evalInput || !evalInput.first) {
      return;
    }
    const prf = {
      eval: { first: base64urlToBuffer(evalInput.first) },
    };
    if (evalInput.second) {
      prf.eval.second = base64urlToBuffer(evalInput.second);
    }
    publicKey.extensions = Object.assign({}, publicKey.extensions || {}, { prf });
  }

  function withPrfResults(out, credential) {
    const extResults = typeof credential.getClientExtensionResults === 'function'
      ? credential.getClientExtensionResults()
      : null;
    const prf = extResults && extResults.prf;
    if (!prf) {
      return out;
    }
    const prfJson = {};
    if (typeof prf.enabled === 'boolean') {
      prfJson.enabled = prf.enabled;
    }
    if (prf.results && prf.results.first) {
      prfJson.results = { first: bufferToBase64url(prf.results.first) };
      if (prf.results.second) {
        prfJson.results.second = bufferToBase64url(prf.results.second);
      }
    }
    out.clientExtensionResults = Object.assign({}, out.clientExtensionResults || {}, {
      prf: prfJson,
    });
    return out;
  }

  class PlatformError {
    constructor(code, message, details) {
      this.code = code;
      this.message = message;
      this.details = details;
    }
    static fromDOMException(error) {
      if (error.name === 'NotAllowedError') {
        return PlatformError.cancelled();
      }
      return new PlatformError(error.name, error.message || '', '');
    }
    static fromCreateDOMException(error, isConditional) {
      if (error.name === 'InvalidStateError') {
        return new PlatformError('exclude-credentials-match', error.message || '', '');
      }
      if (error.name === 'NotAllowedError') {
        if (isConditional) {
          return new PlatformError('not-eligible', error.message || '', '');
        }
        return PlatformError.fromDOMException(error);
      }
      return PlatformError.fromDOMException(error);
    }
    static conditionalCreateUnsupported() {
      return new PlatformError(
        'conditional-create-unsupported',
        'This browser does not support conditional passkey creation.',
        ''
      );
    }
    static unknownError(error) {
      return new PlatformError('unknown', String(error), '');
    }
    static cancelled() {
      return new PlatformError('cancelled', 'operation was cancelled by the user.', '');
    }
    static suppressedError(error) {
      return new PlatformError('suppressed', String(error), '');
    }
  }

  async function isConditionalCreateAvailable() {
    const fn = window.PublicKeyCredential && window.PublicKeyCredential.getClientCapabilities;
    if (typeof fn !== 'function') return false;
    try {
      const capabilities = await fn.call(window.PublicKeyCredential);
      return Boolean(capabilities && capabilities.conditionalCreate === true);
    } catch (_) {
      return false;
    }
  }

  class PasskeyAuthenticatorImpl {
    constructor() {
      this._abortController = undefined;
    }

    async register(params) {
      let isConditional = false;
      try {
        this._abortController = new AbortController();
        const typedParams = JSON.parse(params);
        typedParams.signal = this._abortController.signal;
        isConditional = typedParams.mediation === 'conditional';
        const request = createRequestFromJSON(typedParams);
        applyPrfInput(request.publicKey, typedParams.publicKey && typedParams.publicKey.extensions);

        if (isConditional) {
          if (!(await isConditionalCreateAvailable())) {
            throw PlatformError.conditionalCreateUnsupported();
          }
          request.mediation = 'conditional';
        }

        const credential = await navigator.credentials.create(request);
        const out = createResponseToJSON(credential);
        return JSON.stringify(withPrfResults(out, credential));
      } catch (e) {
        let error;
        if (e instanceof PlatformError) {
          error = e;
        } else if (e === ABORTED_BY_USER) {
          error = PlatformError.cancelled();
        } else if (typeof DOMException !== 'undefined' && e instanceof DOMException) {
          error = PlatformError.fromCreateDOMException(e, isConditional);
        } else if (typeof e === 'string') {
          error = PlatformError.unknownError(e);
        } else {
          error = PlatformError.unknownError((e && e.message) || '-');
        }
        return Promise.reject(JSON.stringify(error));
      }
    }

    async login(params) {
      try {
        this._abortController = new AbortController();
        const typedParams = JSON.parse(params);
        typedParams.signal = this._abortController.signal;
        const request = getRequestFromJSON(typedParams);
        applyPrfInput(request.publicKey, typedParams.publicKey && typedParams.publicKey.extensions);

        const credential = await navigator.credentials.get(request);
        const out = getResponseToJSON(credential);
        return JSON.stringify(withPrfResults(out, credential));
      } catch (e) {
        let error;
        if (typeof DOMException !== 'undefined' && e instanceof DOMException) {
          error = PlatformError.fromDOMException(e);
        } else if (typeof e === 'string') {
          error = PlatformError.unknownError(e);
        } else if (e === ABORTED_BY_USER) {
          error = PlatformError.suppressedError(e);
        } else {
          error = PlatformError.unknownError((e && e.message) || '-');
        }
        return Promise.reject(JSON.stringify(error));
      }
    }

    abortCurrentWebAuthnOperation() {
      if (!this._abortController) return;
      this._abortController.abort(ABORTED_BY_USER);
    }
  }

  let instance = new PasskeyAuthenticatorImpl();

  exports.init = function init() {
    instance = new PasskeyAuthenticatorImpl();
  };

  exports.register = function register(params) {
    return instance.register(params);
  };

  exports.login = function login(params) {
    return instance.login(params);
  };

  exports.cancelCurrentAuthenticatorOperation = function cancelCurrentAuthenticatorOperation() {
    instance.abortCurrentWebAuthnOperation();
  };

  exports.hasPasskeySupport = function hasPasskeySupport() {
    return Boolean(typeof window !== 'undefined' && window.PublicKeyCredential);
  };

  exports.isUserVerifyingPlatformAuthenticatorAvailable = async function isUserVerifyingPlatformAuthenticatorAvailable() {
    if (typeof window === 'undefined' || !window.PublicKeyCredential) {
      return undefined;
    }
    try {
      return await window.PublicKeyCredential.isUserVerifyingPlatformAuthenticatorAvailable();
    } catch (_) {
      return undefined;
    }
  };

  exports.isConditionalMediationAvailable = async function isConditionalMediationAvailable() {
    if (typeof window === 'undefined' || !window.PublicKeyCredential || typeof window.PublicKeyCredential.isConditionalMediationAvailable !== 'function') {
      return undefined;
    }
    try {
      return await window.PublicKeyCredential.isConditionalMediationAvailable();
    } catch (_) {
      return undefined;
    }
  };

  return exports;
})({});
