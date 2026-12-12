import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';
import 'package:smart_pharmacy_app/core/constants/app_constants.dart';
import 'package:smart_pharmacy_app/core/database/app_database.dart';
import 'package:smart_pharmacy_app/core/errors/exceptions.dart';
import 'package:smart_pharmacy_app/core/network/cloud_license_service.dart';
import 'package:smart_pharmacy_app/core/services/secure_storage_service.dart';
import 'package:smart_pharmacy_app/core/utils/password_hasher.dart';
import '../domain/auth_repository_interface.dart';
import '../domain/user_role.dart';
import '../domain/user_session.dart';

/// Concrete implementation of authentication and staff management.
class AuthRepository implements IAuthRepository {
  final AppDatabase db;
  final SecureStorageService secureStorage;
  final CloudLicenseService? cloudLicenseService;
  static const _uuid = Uuid();

  AuthRepository({
    required this.db,
    required this.secureStorage,
    this.cloudLicenseService,
  });

  @override
  Future<bool> isPharmacyConfigured() async {
    final settings = await db.select(db.pharmacySettingsTable).get();
    if (settings.isEmpty) return false;
    final users = await (db.select(db.usersTable)..where((tbl) => tbl.deletedAt.isNull())).get();
    return users.isNotEmpty;
  }

  @override
  Future<PharmacySetting?> getPharmacySettings() async {
    return db.select(db.pharmacySettingsTable).getSingleOrNull();
  }

  @override
  Future<UserSession> setupInitialPharmacy({
    String? pharmacyUid,
    required String pharmacyName,
    String? pharmacyNameBn,
    required String contactPhone,
    String? licenseNumber,
    required String address,
    String? addressBn,
    String? mapPinUrl,
    String currencySymbol = AppConstants.defaultCurrencySymbol,
    required String ownerFullName,
    String? ownerPhone,
    required String ownerUsername,
    required String ownerPassword,
  }) async {
    final existingSettings = await getPharmacySettings();
    final existingUsers = await (db.select(db.usersTable)..where((tbl) => tbl.deletedAt.isNull())).get();
    if (existingSettings != null && existingUsers.isNotEmpty) {
      throw AppException('Pharmacy has already been initialized on this device.');
    }

    final trimmedUsername = ownerUsername.trim().toLowerCase();
    if (trimmedUsername.isEmpty) {
      throw AppException('Owner username cannot be empty.');
    }
    if (ownerPassword.length < 6) {
      throw AppException('Owner password must be at least 6 characters.');
    }

    final trimmedName = pharmacyName.trim();
    final effectiveNameBn = (pharmacyNameBn != null && pharmacyNameBn.trim().isNotEmpty)
        ? pharmacyNameBn.trim()
        : trimmedName;
    final trimmedAddress = address.trim();
    final effectiveAddressBn = (addressBn != null && addressBn.trim().isNotEmpty)
        ? addressBn.trim()
        : trimmedAddress;

    final resolvedPharmacyUid = existingSettings?.pharmacyUid ??
        ((pharmacyUid != null && pharmacyUid.trim().isNotEmpty)
            ? pharmacyUid.trim()
            : _uuid.v4());
    final ownerId = _uuid.v4();
    final now = DateTime.now();
    final passwordHash = PasswordHasher.hashPassword(ownerPassword);

    await db.transaction(() async {
      // 1. Insert or Update Pharmacy Settings
      if (existingSettings == null) {
        await db.into(db.pharmacySettingsTable).insert(
              PharmacySettingsTableCompanion(
                pharmacyUid: Value(resolvedPharmacyUid),
                pharmacyName: Value(trimmedName),
                pharmacyNameBn: Value(effectiveNameBn),
                licenseNumber: Value(licenseNumber?.trim()),
                contactPhone: Value(contactPhone.trim()),
                address: Value(trimmedAddress),
                addressBn: Value(effectiveAddressBn),
                mapPinUrl: Value(mapPinUrl?.trim()),
                currencySymbol: Value(currencySymbol.trim()),
                createdAt: Value(now),
                updatedAt: Value(now),
              ),
            );
      } else {
        await (db.update(db.pharmacySettingsTable)
              ..where((tbl) => tbl.pharmacyUid.equals(resolvedPharmacyUid)))
            .write(
          PharmacySettingsTableCompanion(
            pharmacyName: Value(trimmedName),
            pharmacyNameBn: Value(effectiveNameBn),
            licenseNumber: Value(licenseNumber?.trim()),
            contactPhone: Value(contactPhone.trim()),
            address: Value(trimmedAddress),
            addressBn: Value(effectiveAddressBn),
            mapPinUrl: Value(mapPinUrl?.trim()),
            currencySymbol: Value(currencySymbol.trim()),
            updatedAt: Value(now),
          ),
        );
      }

      // 2. Insert Master Owner User
      await db.into(db.usersTable).insert(
            UsersTableCompanion(
              id: Value(ownerId),
              pharmacyUid: Value(resolvedPharmacyUid),
              fullName: Value(ownerFullName.trim()),
              phone: Value(ownerPhone?.trim()),
              username: Value(trimmedUsername),
              passwordHash: Value(passwordHash),
              role: const Value(AppConstants.roleOwner),
              isActive: const Value(true),
              createdAt: Value(now),
              updatedAt: Value(now),
              syncStatus: const Value(AppConstants.syncSynced),
            ),
          );
    });

    final existingSession = await secureStorage.getLicenseValidUntil();
    if (existingSession == null) {
      await secureStorage.saveLicenseSession(
        validUntil: now.add(const Duration(days: 30)),
        daysRemaining: 30,
        status: 'ACTIVE',
      );
    }

    final session = UserSession(
      userId: ownerId,
      username: trimmedUsername,
      fullName: ownerFullName.trim(),
      role: UserRole.owner,
      pharmacyUid: resolvedPharmacyUid,
      pharmacyName: pharmacyName.trim(),
      currencySymbol: currencySymbol.trim(),
      token: _uuid.v4(),
      loginTimestamp: now,
      isLicenseExpired: false,
    );

    // Save persistent desktop session
    await secureStorage.saveSession(session);
    return session;
  }

  @override
  Future<UserSession> login({
    required String username,
    required String password,
  }) async {
    final trimmedUsername = username.trim().toLowerCase().replaceFirst(RegExp(r'^@'), '');
    final user = await (db.select(db.usersTable)
          ..where((tbl) => tbl.username.equals(trimmedUsername) & tbl.deletedAt.isNull()))
        .getSingleOrNull();

    if (user != null) {
      if (!user.isActive) {
        throw AppException('This account has been deactivated. Contact the Administrator.');
      }

      final isCorrectPassword = PasswordHasher.verifyPassword(password, user.passwordHash);
      if (!isCorrectPassword) {
        throw AppException('Invalid username or password.');
      }

      final pharmacy = await (db.select(db.pharmacySettingsTable)
            ..where((tbl) => tbl.pharmacyUid.equals(user.pharmacyUid)))
          .getSingleOrNull();

      final clientSecret = await secureStorage.getCloudClientSecret();
      final isDeviceBound = clientSecret != null && clientSecret.isNotEmpty;

      // 1. Check if license session is expired locally in Secure Storage
      bool isLicenseExpired = await secureStorage.isLicenseSessionExpired();

      // 2. If expired or not yet stored, call server API (/license/validate) to refresh/update session data
      final validUntil = await secureStorage.getLicenseValidUntil();
      if ((isLicenseExpired || validUntil == null) && cloudLicenseService != null) {
        try {
          final licenseKey = await secureStorage.getCloudLicenseKey();
          if (licenseKey != null && licenseKey.isNotEmpty) {
            if (isDeviceBound) {
              // Bound device: call /license/validate with HMAC signature
              final val = await cloudLicenseService!.validateLicense();
              if (val.success) {
                isLicenseExpired = false;
              } else if (val.licenseStatus == 'EXPIRED') {
                isLicenseExpired = true;
              }
            } else {
              // Unbound machine: check status via /pharmacy/status
              final statusRes = await cloudLicenseService!.checkStatus();
              if (statusRes.success) {
                final exp = statusRes.licenseStatus?.toUpperCase() == 'EXPIRED' ||
                    (statusRes.daysRemaining != null && statusRes.daysRemaining! <= 0) ||
                    (statusRes.validUntil != null && DateTime.now().isAfter(DateTime.parse(statusRes.validUntil!)));
                isLicenseExpired = exp;
              }
            }
          }
        } catch (_) {
          // If offline / server unreachable, retain current isLicenseExpired status
        }
      }

      final session = UserSession(
        userId: user.id,
        username: user.username,
        fullName: user.fullName,
        role: UserRole.fromCode(user.role),
        pharmacyUid: user.pharmacyUid,
        pharmacyName: pharmacy?.pharmacyName ?? 'Smart Pharmacy',
        currencySymbol: pharmacy?.currencySymbol ?? AppConstants.defaultCurrencySymbol,
        token: _uuid.v4(),
        loginTimestamp: DateTime.now(),
        isDeviceBound: isDeviceBound,
        isLicenseExpired: isLicenseExpired,
      );

      await secureStorage.saveSession(session);
      return session;
    }

    // If local user was not found, attempt online owner verification for new/unbound machines
    if (cloudLicenseService != null) {
      final verification = await cloudLicenseService!.verifyOwnerCredentials(
        identifier: username,
        password: password,
      );

      if (!verification.success) {
        if (verification.isConnectionError) {
          throw AppException(
            'Cannot verify credentials offline on this new device. Please check your internet connection and try again.',
          );
        }
        throw AppException(verification.message ?? 'Invalid username or password.');
      }

      // Online verification succeeded! Owner exists on the cloud server.
      final pharmacyData = verification.pharmacy;
      final ownerData = verification.owner;
      final licenseSummary = verification.licenseSummary;
      final isCallingDeviceBound = verification.isCallingDeviceBound;

      final pharmacyUid = pharmacyData?['id']?.toString() ?? _uuid.v4();
      final pharmacyName = pharmacyData?['pharmacy_name']?.toString() ?? 'Smart Pharmacy';
      final rawNameBn = pharmacyData?['pharmacy_name_bn']?.toString();
      final pharmacyNameBn = (rawNameBn != null && rawNameBn.trim().isNotEmpty)
          ? rawNameBn.trim()
          : pharmacyName;
      final tradeLicense = pharmacyData?['trade_license_number']?.toString();
      final pharmacyPhone = pharmacyData?['pharmacy_phone']?.toString() ?? '';
      final pharmacyAddress = pharmacyData?['pharmacy_address']?.toString() ?? '';
      final rawAddressBn = pharmacyData?['pharmacy_address_bn']?.toString();
      final pharmacyAddressBn = (rawAddressBn != null && rawAddressBn.trim().isNotEmpty)
          ? rawAddressBn.trim()
          : pharmacyAddress;
      final mapLocationUrl = pharmacyData?['map_location_url']?.toString();

      final ownerName = ownerData?['name']?.toString() ?? 'Owner';
      final ownerPhone = ownerData?['phone']?.toString();
      final now = DateTime.now();
      final ownerId = _uuid.v4();
      final passwordHash = PasswordHasher.hashPassword(password);

      final existingSettings = await getPharmacySettings();

      await db.transaction(() async {
        // 1. Populate pharmacy settings
        if (existingSettings == null) {
          await db.into(db.pharmacySettingsTable).insert(
            PharmacySettingsTableCompanion(
              pharmacyUid: Value(pharmacyUid),
              pharmacyName: Value(pharmacyName),
              pharmacyNameBn: Value(pharmacyNameBn),
              licenseNumber: Value(tradeLicense),
              contactPhone: Value(pharmacyPhone),
              address: Value(pharmacyAddress),
              addressBn: Value(pharmacyAddressBn),
              mapPinUrl: Value(mapLocationUrl),
              currencySymbol: const Value(AppConstants.defaultCurrencySymbol),
              createdAt: Value(now),
              updatedAt: Value(now),
            ),
          );
        } else {
          await (db.update(db.pharmacySettingsTable)
                ..where((tbl) => tbl.pharmacyUid.equals(existingSettings.pharmacyUid)))
              .write(
            PharmacySettingsTableCompanion(
              pharmacyName: Value(pharmacyName),
              pharmacyNameBn: Value(pharmacyNameBn),
              licenseNumber: Value(tradeLicense),
              contactPhone: Value(pharmacyPhone),
              address: Value(pharmacyAddress),
              addressBn: Value(pharmacyAddressBn),
              mapPinUrl: Value(mapLocationUrl),
              updatedAt: Value(now),
            ),
          );
        }

        // 2. Populate owner user
        await db.into(db.usersTable).insert(
          UsersTableCompanion(
            id: Value(ownerId),
            pharmacyUid: Value(pharmacyUid),
            fullName: Value(ownerName),
            phone: Value(ownerPhone),
            username: Value(trimmedUsername),
            passwordHash: Value(passwordHash),
            role: const Value(AppConstants.roleOwner),
            isActive: const Value(true),
            createdAt: Value(now),
            updatedAt: Value(now),
            syncStatus: const Value(AppConstants.syncSynced),
          ),
        );
      });

      // Set cloud license key in secure storage if present, but DO NOT save client secret (unbound machine)
      final licenseKey = licenseSummary?['license_key']?.toString();
      final status = licenseSummary?['status']?.toString();
      final daysRemaining = licenseSummary?['session_days_remaining'] as int?;
      final validUntilStr = licenseSummary?['valid_until']?.toString();
      final validUntil = validUntilStr != null ? DateTime.tryParse(validUntilStr) : null;

      final isLicenseExpired = (status?.toUpperCase() == 'EXPIRED') ||
          (daysRemaining != null && daysRemaining <= 0) ||
          (validUntil != null && DateTime.now().isAfter(validUntil));

      if (licenseKey != null && licenseKey.isNotEmpty) {
        await secureStorage.saveCloudCredentials(
          licenseKey: licenseKey,
          pharmacyId: pharmacyUid,
        );
      }

      await secureStorage.saveLicenseSession(
        validUntil: validUntil,
        daysRemaining: daysRemaining,
        status: status,
      );

      final session = UserSession(
        userId: ownerId,
        username: trimmedUsername,
        fullName: ownerName,
        role: UserRole.owner,
        pharmacyUid: pharmacyUid,
        pharmacyName: pharmacyName,
        currencySymbol: AppConstants.defaultCurrencySymbol,
        token: _uuid.v4(),
        loginTimestamp: now,
        isDeviceBound: isCallingDeviceBound, // FALSE for unbound machine
        isLicenseExpired: isLicenseExpired,
      );

      await secureStorage.saveSession(session);
      return session;
    }

    throw AppException('Invalid username or password.');
  }

  @override
  Future<UserSession?> restoreSession() async {
    final cachedSession = await secureStorage.getSession();
    if (cachedSession == null) return null;

    // Validate that user still exists and is currently active in SQLite
    final user = await (db.select(db.usersTable)
          ..where((tbl) => tbl.id.equals(cachedSession.userId) & tbl.deletedAt.isNull()))
        .getSingleOrNull();

    if (user == null || !user.isActive) {
      // User was deactivated or deleted while offline: revoke session
      await secureStorage.clearSession();
      return null;
    }

    final pharmacy = await (db.select(db.pharmacySettingsTable)
          ..where((tbl) => tbl.pharmacyUid.equals(user.pharmacyUid)))
        .getSingleOrNull();

    final clientSecret = await secureStorage.getCloudClientSecret();
    final isDeviceBound = (clientSecret != null && clientSecret.isNotEmpty);
    final isLicenseExpired = await secureStorage.isLicenseSessionExpired();

    return cachedSession.copyWith(
      fullName: user.fullName,
      role: UserRole.fromCode(user.role),
      pharmacyName: pharmacy?.pharmacyName ?? cachedSession.pharmacyName,
      currencySymbol: pharmacy?.currencySymbol ?? cachedSession.currencySymbol,
      isDeviceBound: isDeviceBound,
      isLicenseExpired: isLicenseExpired,
    );
  }

  @override
  Future<void> logout() async {
    await secureStorage.clearSession();
  }

  @override
  Future<User> registerUser({
    required String pharmacyUid,
    required String fullName,
    required String username,
    required String password,
    required UserRole role,
    String? phone,
  }) async {
    final trimmedUsername = username.trim().toLowerCase().replaceFirst(RegExp(r'^@'), '');
    if (trimmedUsername.isEmpty) {
      throw AppException('Username cannot be empty.');
    }

    final existing = await (db.select(db.usersTable)
          ..where((tbl) => tbl.username.equals(trimmedUsername) & tbl.deletedAt.isNull()))
        .getSingleOrNull();

    if (existing != null) {
      throw AppException('Username "$trimmedUsername" is already taken.');
    }

    if (password.length < 6) {
      throw AppException('Password must be at least 6 characters long.');
    }

    final id = _uuid.v4();
    final now = DateTime.now();
    final passwordHash = PasswordHasher.hashPassword(password);
    final cleanPhone = phone?.trim();

    await db.into(db.usersTable).insert(
          UsersTableCompanion(
            id: Value(id),
            pharmacyUid: Value(pharmacyUid),
            fullName: Value(fullName.trim()),
            username: Value(trimmedUsername),
            passwordHash: Value(passwordHash),
            role: Value(role.code),
            phone: Value(cleanPhone == null || cleanPhone.isEmpty ? null : cleanPhone),
            isActive: const Value(true),
            createdAt: Value(now),
            updatedAt: Value(now),
            syncStatus: const Value(AppConstants.syncPendingInsert),
          ),
        );

    return (db.select(db.usersTable)..where((tbl) => tbl.id.equals(id))).getSingle();
  }

  @override
  Future<User> updateUser({
    required String userId,
    required String fullName,
    required String username,
    required UserRole role,
    String? phone,
    String? newPassword,
    bool? isActive,
  }) async {
    final trimmedUsername = username.trim().toLowerCase().replaceFirst(RegExp(r'^@'), '');
    if (trimmedUsername.isEmpty) {
      throw AppException('Username cannot be empty.');
    }

    // Check username uniqueness if changed
    final existing = await (db.select(db.usersTable)
          ..where((tbl) => tbl.username.equals(trimmedUsername) & tbl.id.isNotValue(userId) & tbl.deletedAt.isNull()))
        .getSingleOrNull();

    if (existing != null) {
      throw AppException('Username "$trimmedUsername" is already in use by another user.');
    }

    final now = DateTime.now();
    final cleanPhone = phone?.trim();

    String? newHash;
    if (newPassword != null && newPassword.trim().isNotEmpty) {
      if (newPassword.trim().length < 6) {
        throw AppException('New password must be at least 6 characters long.');
      }
      newHash = PasswordHasher.hashPassword(newPassword.trim());
    }

    await (db.update(db.usersTable)..where((tbl) => tbl.id.equals(userId))).write(
      UsersTableCompanion(
        fullName: Value(fullName.trim()),
        username: Value(trimmedUsername),
        role: Value(role.code),
        phone: Value(cleanPhone == null || cleanPhone.isEmpty ? null : cleanPhone),
        passwordHash: newHash != null ? Value(newHash) : const Value.absent(),
        isActive: isActive != null ? Value(isActive) : const Value.absent(),
        updatedAt: Value(now),
        syncStatus: const Value(AppConstants.syncPendingUpdate),
      ),
    );

    return (db.select(db.usersTable)..where((tbl) => tbl.id.equals(userId))).getSingle();
  }

  @override
  Future<List<User>> getUsers(String pharmacyUid) {
    return (db.select(db.usersTable)
          ..where((tbl) => tbl.pharmacyUid.equals(pharmacyUid) & tbl.deletedAt.isNull())
          ..orderBy([
            (tbl) => OrderingTerm(expression: tbl.role, mode: OrderingMode.asc),
            (tbl) => OrderingTerm(expression: tbl.fullName, mode: OrderingMode.asc),
          ]))
        .get();
  }

  @override
  Future<void> setUserActiveState(String userId, bool isActive) async {
    await (db.update(db.usersTable)..where((tbl) => tbl.id.equals(userId))).write(
      UsersTableCompanion(
        isActive: Value(isActive),
        updatedAt: Value(DateTime.now()),
        syncStatus: const Value(AppConstants.syncPendingUpdate),
      ),
    );
  }
}
