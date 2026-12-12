import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:smart_pharmacy_app/core/network/api_client.dart';
import 'package:smart_pharmacy_app/core/network/cloud_license_service.dart';
import 'package:smart_pharmacy_app/core/network/hmac_signer.dart';
import 'package:smart_pharmacy_app/core/services/device_info_service.dart';
import 'package:smart_pharmacy_app/core/services/secure_storage_service.dart';

void main() {
  group('HmacSigner & Cloud License Authentication Tests', () {
    test('generateHeaders computes valid HMAC-SHA256 signature matching API spec', () {
      const clientId = 'PHARMA-TEST-1234';
      const clientSecret = 'super_secret_client_key_32bytes';
      const timestamp = 1730000000;
      final payload = jsonEncode({'license_key': clientId, 'device_uuid': 'hw_device_001'});

      final headers = HmacSigner.generateHeaders(
        clientId: clientId,
        clientSecret: clientSecret,
        payload: payload,
        timestampSeconds: timestamp,
      );

      expect(headers['X-Client-Id'], equals(clientId));
      expect(headers['X-Timestamp'], equals('1730000000'));
      expect(headers['X-Signature'], isNotEmpty);
      expect(headers['X-Signature']!.length, equals(64)); // SHA-256 hex length
    });

    test('SecureStorageService saves and retrieves cloud credentials correctly', () async {
      final storage = SecureStorageService(InMemorySecureStorageClient());

      expect(await storage.getCloudLicenseKey(), isNull);

      await storage.saveCloudCredentials(
        licenseKey: 'PHARMA-1111-2222',
        clientSecret: 'secret_32_chars_long_key_demo',
        pharmacyId: 'pharm-001',
        sessionToken: '1|sanctum_token_abc',
      );

      expect(await storage.getCloudLicenseKey(), equals('PHARMA-1111-2222'));
      expect(await storage.getCloudClientSecret(), equals('secret_32_chars_long_key_demo'));
      expect(await storage.getCloudPharmacyId(), equals('pharm-001'));
      expect(await storage.getCloudSessionToken(), equals('1|sanctum_token_abc'));

      // Device UUID persistent generation
      final deviceUuid1 = await storage.getOrCreateDeviceUuid();
      expect(deviceUuid1.startsWith('hw_'), isTrue);

      final deviceUuid2 = await storage.getOrCreateDeviceUuid();
      expect(deviceUuid2, equals(deviceUuid1)); // Must remain consistent
    });

    test('isConnectionError accurately identifies network down and unreachable server', () {
      expect(CloudLicenseService.isConnectionError('SocketException: OS Error: Network unreachable'), isTrue);
      expect(CloudLicenseService.isConnectionError('ClientException: Connection refused, uri=http://127.0.0.1:8000/api/v1/pharmacy/register'), isTrue);
      expect(CloudLicenseService.isConnectionError('TimeoutException after 0:00:15.000000'), isTrue);
      expect(CloudLicenseService.isConnectionError('AppException: HTTP Error 503'), isTrue);
      expect(CloudLicenseService.isConnectionError('ValidationException: The trade license is already registered'), isFalse);
    });

    test('sanitizeErrorMessage strips sensitive API endpoints and returns friendly message', () {
      final sanitized1 = CloudLicenseService.sanitizeErrorMessage(
        'ClientException with SocketException: Connection refused (OS Error: Connection refused, errno = 111), address = 127.0.0.1, port = 8000, uri=http://127.0.0.1:8000/api/v1/pharmacy/register',
      );
      expect(sanitized1, equals('Unable to connect to the cloud server. Please check your internet connection or try again later.'));
      expect(sanitized1.contains('127.0.0.1'), isFalse);
      expect(sanitized1.contains('/api/v1'), isFalse);

      final sanitized2 = CloudLicenseService.sanitizeErrorMessage(
        'AppException: Trade license number has already been taken.',
      );
      expect(sanitized2, equals('Trade license number has already been taken.'));
      expect(sanitized2.contains('AppException'), isFalse);
    });

    test('registerPharmacy sends pharmacy_name_bn & pharmacy_address_bn and parses 201 & 422 responses', () async {
      late Map<String, dynamic> capturedBody;
      final mockHttp = MockClient((request) async {
        capturedBody = jsonDecode(request.body) as Map<String, dynamic>;
        return http.Response(
          jsonEncode({
            'status': 'success',
            'message': 'Pharmacy registered successfully and hardware device bound.',
            'data': {
              'pharmacy_id': '0192e21b-8f3e-7b19-918c-3e6f982a7b11',
              'pharmacy_name': 'Evergreen Care Pharmacy',
              'verification_status': 'pending',
              'credentials': {
                'license_key': 'PHARMA-7X9Y-2K1M-8N4Q',
                'client_secret': 'secret_hex_123',
                'session_days_limit': 45,
                'valid_until': '2026-11-29T10:15:00+00:00',
              },
            },
          }),
          201,
        );
      });

      final storage = SecureStorageService(InMemorySecureStorageClient());
      final service = CloudLicenseService(
        apiClient: ApiClient(httpClient: mockHttp),
        secureStorage: storage,
        deviceInfo: DeviceInfoService(storage),
      );

      final result = await service.registerPharmacy(
        pharmacyName: 'Evergreen Care Pharmacy',
        pharmacyNameBn: 'এভারগ্রিন কেয়ার ফার্মেসি',
        tradeLicenseNumber: 'TL-2026-DHK-8891',
        pharmacyAddress: 'House 12, Road 4, Dhanmondi, Dhaka',
        pharmacyAddressBn: 'বাড়ি ১২, রোড ৪, ধানমন্ডি, ঢাকা',
        pharmacyPhone: '+8801711223344',
        ownerName: 'Dr. Masud Rahman',
        ownerPhone: '+8801811556677',
        ownerEmail: 'masud@evergreen.com',
        password: 'SecurePass123!',
        passwordConfirmation: 'SecurePass123!',
      );

      expect(result.success, isTrue);
      expect(result.pharmacyId, equals('0192e21b-8f3e-7b19-918c-3e6f982a7b11'));
      expect(capturedBody['pharmacy_name_bn'], equals('এভারগ্রিন কেয়ার ফার্মেসি'));
      expect(capturedBody['pharmacy_address_bn'], equals('বাড়ি ১২, রোড ৪, ধানমন্ডি, ঢাকা'));
      expect(await storage.getCloudPharmacyId(), equals('0192e21b-8f3e-7b19-918c-3e6f982a7b11'));
      expect(await storage.getLicenseDaysRemaining(), equals(45));

      // Verify 422 field errors are surfaced cleanly
      final mock422Http = MockClient((request) async {
        return http.Response(
          jsonEncode({
            'message': 'Validation failed.',
            'errors': {
              'trade_license_number': ['The trade license number has already been taken.'],
            },
          }),
          422,
        );
      });
      final failService = CloudLicenseService(
        apiClient: ApiClient(httpClient: mock422Http),
        secureStorage: storage,
        deviceInfo: DeviceInfoService(storage),
      );
      final failResult = await failService.registerPharmacy(
        pharmacyName: 'Test',
        tradeLicenseNumber: 'DUP-1',
        pharmacyAddress: 'Dhaka',
        pharmacyPhone: '+8801700000000',
        ownerName: 'Owner',
        ownerPhone: '+8801800000000',
        password: 'Password123',
        passwordConfirmation: 'Password123',
      );
      expect(failResult.success, isFalse);
      expect(failResult.message, contains('The trade license number has already been taken.'));
    });
  });
}

