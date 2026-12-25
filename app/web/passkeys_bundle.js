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
    let bytes;
    if (buffer instanceof Uint8Array) {
      bytes = buffer;
    } else if (ArrayBuffer.isView(buffer)) {
      bytes = new Uint8Array(buffer.buffer, buffer.byteOffset, buffer.byteLength);
    } else {
      bytes = new Uint8Array(buffer);
    }
    let binary = '';
    for (let i = 0; i < bytes.length; i++) {
      binary += String.fromCharCode(bytes[i]);
    }
    return btoa(binary).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
  }

  function mapCredentialDescriptor(cred) {
    const mapped = {
      type: cred.type,
      id: base64urlToBuffer(cred.id),
    };
    if (Array.isArray(cred.transports) && cred.transports.length > 0) {
      mapped.transports = cred.transports.filter((t) => typeof t === 'string' && t.length > 0);
      if (mapped.transports.length === 0) {
        delete mapped.transports;
      }
    }
    return mapped;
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
    if (pk.timeout != null) publicKey.timeout = pk.timeout;
    if (pk.authenticatorSelection != null) {
      publicKey.authenticatorSelection = pk.authenticatorSelection;
    }
    if (pk.attestation != null) publicKey.attestation = pk.attestation;
    if (Array.isArray(pk.excludeCredentials) && pk.excludeCredentials.length > 0) {
      publicKey.excludeCredentials = pk.excludeCredentials.map(mapCredentialDescriptor);
    }
    const req = { publicKey };
    if (typedParams.signal != null) req.signal = typedParams.signal;
    return req;
  }

  function createResponseToJSON(credential) {
    const response = credential.response;
    let transports = [];
    if (typeof response.getTransports === 'function') {
      try {
        const raw = response.getTransports();
        if (Array.isArray(raw)) {
          transports = raw.filter((t) => typeof t === 'string');
        }
      } catch (_) {
        transports = [];
      }
    }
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
    if (credential.authenticatorAttachment != null) {
      out.authenticatorAttachment = credential.authenticatorAttachment;
    }
    return out;
  }

  function getRequestFromJSON(typedParams) {
    const pk = typedParams.publicKey;
    const publicKey = {
      challenge: base64urlToBuffer(pk.challenge),
    };
    if (pk.timeout != null) publicKey.timeout = pk.timeout;
    if (pk.rpId != null) publicKey.rpId = pk.rpId;
    if (pk.userVerification != null) {
      publicKey.userVerification = pk.userVerification;
    }
    if (Array.isArray(pk.allowCredentials) && pk.allowCredentials.length > 0) {
      publicKey.allowCredentials = pk.allowCredentials.map(mapCredentialDescriptor);
    }
    const req = { publicKey };
    if (typedParams.mediation != null) req.mediation = typedParams.mediation;
    if (typedParams.signal != null) req.signal = typedParams.signal;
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
    if (credential.authenticatorAttachment != null) {
      out.authenticatorAttachment = credential.authenticatorAttachment;
    }
    return out;
  }

  function applyPrfInput(publicKey, extensions) {
    const prfInput = extensions && extensions.prf;
    if (!prfInput) {
      return;
    }
    const prf = {};
    if (prfInput.eval && prfInput.eval.first) {
      prf.eval = { first: base64urlToBuffer(prfInput.eval.first) };
      if (prfInput.eval.second) {
        prf.eval.second = base64urlToBuffer(prfInput.eval.second);
      }
    }
    if (prfInput.evalByCredential && typeof prfInput.evalByCredential === 'object') {
      const mapped = {};
      for (const [credId, values] of Object.entries(prfInput.evalByCredential)) {
        if (values && values.first) {
          mapped[credId] = { first: base64urlToBuffer(values.first) };
          if (values.second) {
            mapped[credId].second = base64urlToBuffer(values.second);
          }
        }
      }
      if (Object.keys(mapped).length > 0) {
        prf.evalByCredential = mapped;
      }
    }
    if (!prf.eval && !prf.evalByCredential) {
      return;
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
      if (error.name === 'NotAllowedError' || error.name === 'AbortError') {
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
    static noCredentialsAvailable() {
      return new PlatformError('no-credentials-available', 'No passkey credential returned.', '');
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
      const controller = new AbortController();
      this._abortController = controller;
      try {
        const typedParams = JSON.parse(params);
        typedParams.signal = controller.signal;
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
        if (!credential) {
          throw PlatformError.cancelled();
        }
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
        } else if (e && typeof e === 'object' && typeof e.name === 'string' && (e.name === 'NotAllowedError' || e.name === 'AbortError' || e.name === 'InvalidStateError')) {
          error = PlatformError.fromCreateDOMException(e, isConditional);
        } else if (typeof e === 'string') {
          error = PlatformError.unknownError(e);
        } else {
          error = PlatformError.unknownError((e && e.message) || '-');
        }
        return Promise.reject(JSON.stringify(error));
      } finally {
        if (this._abortController === controller) {
          this._abortController = undefined;
        }
      }
    }

    async login(params) {
      const controller = new AbortController();
      this._abortController = controller;
      try {
        const typedParams = JSON.parse(params);
        typedParams.signal = controller.signal;
        const request = getRequestFromJSON(typedParams);
        applyPrfInput(request.publicKey, typedParams.publicKey && typedParams.publicKey.extensions);

        const credential = await navigator.credentials.get(request);
        if (!credential) {
          throw PlatformError.noCredentialsAvailable();
        }
        const out = getResponseToJSON(credential);
        return JSON.stringify(withPrfResults(out, credential));
      } catch (e) {
        let error;
        if (e instanceof PlatformError) {
          error = e;
        } else if (e === ABORTED_BY_USER) {
          error = PlatformError.cancelled();
        } else if (typeof DOMException !== 'undefined' && e instanceof DOMException) {
          error = PlatformError.fromDOMException(e);
        } else if (e && typeof e === 'object' && typeof e.name === 'string' && (e.name === 'NotAllowedError' || e.name === 'AbortError')) {
          error = PlatformError.fromDOMException(e);
        } else if (typeof e === 'string') {
          error = PlatformError.unknownError(e);
        } else {
          error = PlatformError.unknownError((e && e.message) || '-');
        }
        return Promise.reject(JSON.stringify(error));
      } finally {
        if (this._abortController === controller) {
          this._abortController = undefined;
        }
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
