import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:smart_pharmacy_app/core/database/app_database.dart';
import 'package:smart_pharmacy_app/core/database/database_provider.dart';
import 'package:smart_pharmacy_app/core/network/cloud_license_service.dart';
import 'package:smart_pharmacy_app/core/services/secure_storage_service.dart';
import '../../data/auth_repository.dart';
import '../../domain/auth_repository_interface.dart';
import '../../domain/user_role.dart';
import '../../domain/user_session.dart';

/// Secure storage provider.
final secureStorageServiceProvider = Provider<SecureStorageService>((ref) {
  return SecureStorageService();
});

/// Auth repository provider.
final authRepositoryProvider = Provider<IAuthRepository>((ref) {
  final db = ref.watch(databaseProvider);
  final secureStorage = ref.watch(secureStorageServiceProvider);
  final cloudLicenseService = ref.watch(cloudLicenseServiceProvider);
  return AuthRepository(
    db: db,
    secureStorage: secureStorage,
    cloudLicenseService: cloudLicenseService,
  );
});

enum AuthStatus {
  initial,
  loading,
  setupRequired,
  unauthenticated,
  authenticated,
}

class AuthState {
  final AuthStatus status;
  final UserSession? session;
  final PharmacySetting? pharmacySetting;
  final String? errorMessage;
  final bool isSubmitting;

  const AuthState({
    this.status = AuthStatus.initial,
    this.session,
    this.pharmacySetting,
    this.errorMessage,
    this.isSubmitting = false,
  });

  bool get isAuthenticated => status == AuthStatus.authenticated && session != null;
  bool get isSetupRequired => status == AuthStatus.setupRequired;
  UserRole? get role => session?.role;

  AuthState copyWith({
    AuthStatus? status,
    UserSession? session,
    PharmacySetting? pharmacySetting,
    String? errorMessage,
    bool? isSubmitting,
    bool clearError = false,
  }) {
    return AuthState(
      status: status ?? this.status,
      session: session ?? this.session,
      pharmacySetting: pharmacySetting ?? this.pharmacySetting,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      isSubmitting: isSubmitting ?? this.isSubmitting,
    );
  }
}

class AuthController extends Notifier<AuthState> {
  @override
  AuthState build() => const AuthState();

  IAuthRepository get _authRepo => ref.read(authRepositoryProvider);

  /// Checks database and persistent secure storage on application boot.
  Future<void> initializeAuth() async {
    state = state.copyWith(status: AuthStatus.loading, clearError: true);

    try {
      final isConfigured = await _authRepo.isPharmacyConfigured();

      if (!isConfigured) {
        state = state.copyWith(status: AuthStatus.setupRequired);
        return;
      }

      final pharmacy = await _authRepo.getPharmacySettings();

      // Check persistent session in desktop secure credentials manager
      final restoredSession = await _authRepo.restoreSession();

      if (restoredSession != null) {
        state = state.copyWith(
          status: AuthStatus.authenticated,
          session: restoredSession,
          pharmacySetting: pharmacy,
        );
      } else {
        state = state.copyWith(
          status: AuthStatus.unauthenticated,
          pharmacySetting: pharmacy,
        );
      }
    } catch (e) {
      state = state.copyWith(
        status: AuthStatus.unauthenticated,
        errorMessage: 'Failed to initialize session: $e',
      );
    }
  }

  /// Initial setup for first run: creates pharmacy tenant & Owner.
  Future<bool> setupInitialPharmacy({
    String? pharmacyUid,
    required String pharmacyName,
    String? pharmacyNameBn,
    required String contactPhone,
    String? licenseNumber,
    required String address,
    String? addressBn,
    String? mapPinUrl,
    String currencySymbol = '৳',
    required String ownerFullName,
    String? ownerPhone,
    required String ownerUsername,
    required String ownerPassword,
  }) async {
    state = state.copyWith(isSubmitting: true, clearError: true);

    try {
      final session = await _authRepo.setupInitialPharmacy(
        pharmacyUid: pharmacyUid,
        pharmacyName: pharmacyName,
        pharmacyNameBn: pharmacyNameBn,
        contactPhone: contactPhone,
        licenseNumber: licenseNumber,
        address: address,
        addressBn: addressBn,
        mapPinUrl: mapPinUrl,
        currencySymbol: currencySymbol,
        ownerFullName: ownerFullName,
        ownerPhone: ownerPhone,
        ownerUsername: ownerUsername,
        ownerPassword: ownerPassword,
      );

      final pharmacy = await _authRepo.getPharmacySettings();

      state = state.copyWith(
        status: AuthStatus.authenticated,
        session: session,
        pharmacySetting: pharmacy,
        isSubmitting: false,
      );
      return true;
    } catch (e) {
      state = state.copyWith(
        isSubmitting: false,
        errorMessage: e.toString().replaceFirst('AppException: ', ''),
      );
      return false;
    }
  }

  /// Logs in with local password verification and persists session.
  Future<bool> login({
    required String username,
    required String password,
  }) async {
    state = state.copyWith(isSubmitting: true, clearError: true);

    try {
      final session = await _authRepo.login(
        username: username,
        password: password,
      );

      final pharmacy = await _authRepo.getPharmacySettings();

      state = state.copyWith(
        status: AuthStatus.authenticated,
        session: session,
        pharmacySetting: pharmacy,
        isSubmitting: false,
      );
      return true;
    } catch (e) {
      state = state.copyWith(
        isSubmitting: false,
        errorMessage: e.toString().replaceFirst('AppException: ', ''),
      );
      return false;
    }
  }

  /// Explicit logout: revokes persistent desktop credentials.
  Future<void> logout() async {
    state = state.copyWith(status: AuthStatus.loading);
    await _authRepo.logout();
    final pharmacy = await _authRepo.getPharmacySettings();
    state = AuthState(
      status: AuthStatus.unauthenticated,
      pharmacySetting: pharmacy,
    );
  }

  /// Silently refreshes pharmacy settings and active session after database restore
  /// without changing AuthStatus to loading (which would unmount the app shell).
  Future<void> reloadAfterRestore() async {
    try {
      final pharmacy = await _authRepo.getPharmacySettings();
      final restoredSession = await _authRepo.restoreSession();
      if (restoredSession != null) {
        state = state.copyWith(
          status: AuthStatus.authenticated,
          session: restoredSession,
          pharmacySetting: pharmacy,
        );
      }
    } catch (_) {}
  }

  void clearError() {
    state = state.copyWith(clearError: true);
  }

  /// Navigates to the sign-in / license activation screen.
  void goToSignIn() {
    state = state.copyWith(status: AuthStatus.unauthenticated, clearError: true);
  }

  /// Navigates to the initial setup / onboarding screen.
  void goToSetup() {
    state = state.copyWith(status: AuthStatus.setupRequired, clearError: true);
  }

  /// Updates current session device binding and license expiration state in-memory and persistent storage.
  void updateSessionBinding({bool? isBound, bool? isLicenseExpired}) {
    if (state.session != null) {
      final updated = state.session!.copyWith(
        isDeviceBound: isBound ?? state.session!.isDeviceBound,
        isLicenseExpired: isLicenseExpired ?? state.session!.isLicenseExpired,
      );
      state = state.copyWith(session: updated);
      ref.read(secureStorageServiceProvider).saveSession(updated);
    }
  }

  /// Refreshes license expiration status from SecureStorage.
  Future<void> refreshLicenseSession() async {
    final secureStorage = ref.read(secureStorageServiceProvider);
    final isExpired = await secureStorage.isLicenseSessionExpired();
    if (state.session != null && state.session!.isLicenseExpired != isExpired) {
      final updated = state.session!.copyWith(isLicenseExpired: isExpired);
      state = state.copyWith(session: updated);
      await secureStorage.saveSession(updated);
    }
  }
}

final authControllerProvider =
    NotifierProvider<AuthController, AuthState>(AuthController.new);

// Helper selector providers
final currentUserSessionProvider = Provider<UserSession?>((ref) {
  return ref.watch(authControllerProvider).session;
});

final currentUserRoleProvider = Provider<UserRole?>((ref) {
  return ref.watch(authControllerProvider).role;
});

