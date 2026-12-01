/// Nearby sync between an athlete's devices.
///
/// The desktop runs a [SyncServer] and shows a pairing code; the phone scans
/// it, pairs with a [SyncClient] and sends its changes. Each side has a
/// [DeviceIdentity] kept in the app's secure storage. The phone trusts only
/// the certificate the code names; the desktop trusts only devices that
/// present the secret it issued when they paired.
library;

export 'package:fjelia_core/services/sync/pairing.dart';
export 'package:fjelia_data/sync.dart' show PeerRole, SyncPeer, SyncStore;

export 'src/client.dart';
export 'src/identity.dart' show DeviceIdentity, SecretStore;
export 'src/pro_pass.dart';
export 'src/protocol.dart'
    show
        PeerLocator,
        SyncRefused,
        bonjourDeviceKey,
        bonjourServiceType,
        defaultSyncPort,
        isMediaFileName,
        maxMediaBytes,
        mediaPath;
export 'src/identity/introduce.dart' show PersonSide, personPath;
export 'src/identity/change_relay.dart' show ChangeRelay;
export 'src/identity/link.dart';
export 'src/identity/link_book.dart';
export 'src/identity/listing.dart';
export 'src/identity/message_relay.dart';
export 'src/identity/profile.dart' show Profile, maxProfilePhotoBytes;
export 'src/identity/person.dart' show PersonIdentity, recoveryLookup;
export 'src/identity/recovery.dart';
export 'src/identity/relay_client.dart'
    show RelayAlert, RelayClient, RelayError, RelayTransport;
export 'src/server.dart';
