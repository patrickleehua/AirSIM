#!/bin/sh
# Compile the app's own protocol sources for macOS. Nothing under iOS/ changes.
# usage: build.sh <repo root> <output directory>
set -eu
APP=$1/iOS/AirSIM; SHARED=$1/iOS/Shared; OUT=$2
HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
# Copy one whole top-level declaration out of a file that also needs UIKit.
take() {
  awk -v start="$2" 'index($0,start)==1{on=1;found=1} on{print} on&&/^}/{exit} END{if(!found)exit 1}' "$APP/$1" ||
    { echo "iOS source moved: $1: $2" >&2; exit 1; }
}
{
  echo 'import Foundation'; echo 'import Network'
  take VoIPPushController.swift 'struct AgentPushRegistration:'
  take VoIPPushController.swift 'struct AgentPushStatus:'
  take VoIPPushController.swift 'struct IncomingVoIPCall:'
  take VoIPPushController.swift 'enum VoIPPushPayloadError:'
  take VoIPPushController.swift 'enum CallTransport:'
  take VoIPPushController.swift 'enum CloudModePreference {'
  take VoIPPushController.swift 'enum LocalModePreference {'
  take IPhoneCloudCallSession.swift 'enum CloudMediaTransport:'
  take AirSIMSetupView.swift 'struct NotificationForwardingConfig:'
  take AirSIMSetupView.swift 'struct NotificationForwardingDestination:'
  take AirSIMSetupView.swift 'enum NotificationForwardingChannel:'
  take VoBLECentralController.swift 'enum VoBLECentralError:'
  take AppModel.swift 'extension AndroidSIMSlot {'
  take AppModel.swift 'enum AgentEventCursor {'
  take AppModel.swift 'enum LocalCallAudioRollbackReason:'
  take DeviceCallActionRouter.swift 'struct DeviceBackendCall:'
  take DeviceCallActionRouter.swift 'enum DeviceCallRoutingError:'
  take AudioSessionController.swift 'enum VoWLANCallRecoveryPolicy {'
  take AudioSessionController.swift 'struct CallPCMBinding:'
  take AudioSessionController.swift 'enum PCMRoute:'
  take AudioSessionController.swift 'enum VoWLANPCMHandshake {'
  take AudioSessionController.swift 'final class PCMHandshakeSequence {'
  take AudioSessionController.swift 'struct PCMFrameAccumulator {'
  take AudioSessionController.swift 'final class NetworkPCMTransport:'
  take AudioSessionController.swift 'struct NetworkPCMStatistics:'
} >"$OUT/Extracted.swift"
cd "$APP"
PRIVATE_RELAY=; [ ! -f PrivateRelay.swift ] || PRIVATE_RELAY=PrivateRelay.swift # since v0.9.13
xcrun swiftc -module-cache-path "$OUT/cache" -suppress-warnings -o "$OUT/ios-client" \
  APIModels.swift AirSIMAPI.swift AgentVerboseTrace.swift CallLifecycleStore.swift \
  ConnectionModePreference.swift DeviceCallRegistry.swift E2EKeyStore.swift E2EPairing.swift \
  E2ESMS.swift E2ESMSPush.swift LocalDeviceDirectory.swift NearbyPairingBrowser.swift \
  NetworkRoutePreferences.swift RelayEgressGate.swift SMSConversationPresentation.swift SamsungPairingClient.swift \
  SamsungPairingCrypto.swift VoWLANAuth.swift VoWLANController.swift WiredHTTPTransport.swift \
  "$SHARED/AirSIMWidgetSnapshot.swift" "$SHARED/CallerNumber.swift" "$SHARED/WatchCallPayload.swift" \
  "$OUT/Extracted.swift" $PRIVATE_RELAY "$HERE/Stubs.swift" "$HERE/main.swift"
