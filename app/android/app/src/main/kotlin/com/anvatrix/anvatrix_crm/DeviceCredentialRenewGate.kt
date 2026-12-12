package com.anvatrix.anvatrix_crm

/**
 * Single-flight gate for rotating the SHARED install credential. Call sync
 * (CallDeviceCredentialCoordinator) and movement (MovementControlClient) both hit
 * POST /v1/mobile/devices/renew and rewrite the same SecureTokenStore envelope; two
 * in-flight rotations can otherwise commit divergent secrets locally vs server-side
 * and strand the install as auth_dead. Renewal bodies synchronize here and re-read
 * the store inside the lock so each rotation starts from the freshest secret.
 */
internal object DeviceCredentialRenewGate {
    val lock = Any()
}
