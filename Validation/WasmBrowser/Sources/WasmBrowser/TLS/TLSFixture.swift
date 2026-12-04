// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

// Public test-only identity generated with OpenSSL, never a real service key.
// Valid November 2026 through November 2046; regenerate before expiry.
enum TLSFixture {
	static let certificate = """
		-----BEGIN CERTIFICATE-----
		MIIBrTCCAVKgAwIBAgIUZnWCcq4abfTY3D1KH9vfPAynw/owCgYIKoZIzj0EAwIw
		FzEVMBMGA1UEAwwMY291bnRlci50ZXN0MB4XDTI2MTEwNjIyNTgxNVoXDTQ2MTEw
		MTIyNTgxNVowFzEVMBMGA1UEAwwMY291bnRlci50ZXN0MFkwEwYHKoZIzj0CAQYI
		KoZIzj0DAQcDQgAENBsH2u1MYdxCHmwuWKOMPU4Osh1bhmFWA/Tu99T2VKA8m+3k
		m0E1gl2Rf2s6DuxbvVIZDwVrGtYZuvFw3T5/8qN8MHowHQYDVR0OBBYEFC9t8NDl
		/J63lmxzr7oA1vSK2OIKMB8GA1UdIwQYMBaAFC9t8NDl/J63lmxzr7oA1vSK2OIK
		MBcGA1UdEQQQMA6CDGNvdW50ZXIudGVzdDAPBgNVHRMBAf8EBTADAQH/MA4GA1Ud
		DwEB/wQEAwIChDAKBggqhkjOPQQDAgNJADBGAiEAxBqV2Wa+BQCuwJXbu88Lb1kR
		RjUKaCtxNlKEveZPrFQCIQCLrvYQNYGz5JmKjLVuHdZ+SX7c9BQQKfKwcwq/g5ie
		Mw==
		-----END CERTIFICATE-----
		"""
	static let privateKey = """
		-----BEGIN PRIVATE KEY-----
		MIGHAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBG0wawIBAQQg9b5ECrQYpQKXUq6X
		h7D5tcnSllWSzmQDynh1e+6FQ42hRANCAAQ0Gwfa7Uxh3EIebC5Yo4w9Tg6yHVuG
		YVYD9O731PZUoDyb7eSbQTWCXZF/azoO7Fu9UhkPBWsa1hm68XDdPn/y
		-----END PRIVATE KEY-----
		"""
}
