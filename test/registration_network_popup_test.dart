import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_pharmacy_app/core/network/cloud_license_service.dart';
import 'package:smart_pharmacy_app/features/auth/presentation/views/initial_setup_screen.dart';

class _FailingCloudLicenseService implements CloudLicenseService {
  final bool isConnection;
  final String errorMessage;
  String? lastPharmacyNameBn;
  String? lastPharmacyAddressBn;
  String? lastOpeningHours;
  String? lastOwnerAddress;

  _FailingCloudLicenseService({
    required this.isConnection,
    required this.errorMessage,
  });

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);

  @override
  Future<CloudRegistrationResult> registerPharmacy({
    required String pharmacyName,
    String? pharmacyNameBn,
    required String tradeLicenseNumber,
    required String pharmacyAddress,
    String? pharmacyAddressBn,
    required String pharmacyPhone,
    String? openingHours,
    String? mapLocationUrl,
    required String ownerName,
    required String ownerPhone,
    String? ownerEmail,
    String? ownerAddress,
    required String password,
    required String passwordConfirmation,
  }) async {
    lastPharmacyNameBn = pharmacyNameBn;
    lastPharmacyAddressBn = pharmacyAddressBn;
    lastOpeningHours = openingHours;
    lastOwnerAddress = ownerAddress;
    return CloudRegistrationResult(
      success: false,
      isConnectionError: isConnection,
      message: errorMessage,
    );
  }
}

void main() {
  group('Initial Setup Registration Internet Requirement Tests', () {
    testWidgets('Popups clean notification when internet or server API is unavailable', (tester) async {
      tester.view.physicalSize = const Size(1920, 1080);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final mockFailingService = _FailingCloudLicenseService(
        isConnection: true,
        errorMessage: 'Unable to reach the registration server. Please check your internet connection and try again.',
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            cloudLicenseServiceProvider.overrideWithValue(mockFailingService),
          ],
          child: const MaterialApp(
            home: InitialSetupScreen(),
          ),
        ),
      );

      await tester.pumpAndSettle();

      // Verify mandatory online registration indicator is rendered
      expect(find.text('Online Registration (Mandatory)'), findsOneWidget);
      expect(find.text('An active internet connection is required to register and bind this device.'), findsOneWidget);

      // Verify Bangla and optional fields are present at the expected positions
      expect(find.text('Pharmacy Name in Bangla'), findsOneWidget);
      expect(find.text('Pharmacy Address in Bangla'), findsOneWidget);
      expect(find.text('Opening Hours (Optional)'), findsOneWidget);
      expect(find.text('Owner Address (Optional)'), findsOneWidget);
      final nameY = tester.getTopLeft(find.text('Pharmacy Name *')).dy;
      final nameBnY = tester.getTopLeft(find.text('Pharmacy Name in Bangla')).dy;
      final licenseY = tester.getTopLeft(find.text('License / Registration Number')).dy;
      expect(nameBnY, greaterThan(nameY));
      expect(nameBnY, lessThan(licenseY));

      final addrY = tester.getTopLeft(find.text('Physical Address *')).dy;
      final addrBnY = tester.getTopLeft(find.text('Pharmacy Address in Bangla')).dy;
      final currencyY = tester.getTopLeft(find.text('Currency Symbol *')).dy;
      expect(addrBnY, greaterThan(addrY));
      expect(addrBnY, lessThan(currencyY));

      // Fill in required owner credentials (leave optional fields blank)
      final nameFields = find.byType(TextFormField);
      // Field indices:
      // 0: Pharmacy Name, 1: Pharmacy Name in Bangla, 2: License, 3: Phone,
      // 4: Address, 5: Pharmacy Address in Bangla, 6: Currency, 7: Map Pin, 8: Opening Hours
      // 9: Owner Full Name, 10: Owner Phone, 11: Owner Email, 12: Owner Address,
      // 13: Owner Username, 14: Password, 15: Confirm Password
      await tester.enterText(nameFields.at(9), 'Dr. John Doe');
      await tester.enterText(nameFields.at(10), '+880 1711-000000');
      await tester.enterText(nameFields.at(13), 'owner');
      await tester.enterText(nameFields.at(14), 'password123');
      await tester.enterText(nameFields.at(15), 'password123');

      // Click "Complete Setup & Register"
      final submitButton = find.text('Complete Setup & Register');
      expect(submitButton, findsOneWidget);
      await tester.tap(submitButton);
      await tester.pumpAndSettle();

      // Verify blank Bangla fields fall back, default opening hours is sent, and omitted owner address remains null
      expect(mockFailingService.lastPharmacyNameBn, equals('Smart Pharmacy & Healthcare'));
      expect(
        mockFailingService.lastPharmacyAddressBn,
        equals('11/1 Shaheed Abrar Fahad Avenue, GPO, Zero Point, Gulistan, Dhaka-1000.'),
      );
      expect(mockFailingService.lastOpeningHours, equals('9:00AM-1:00PM, 2:00PM-11:00PM'));
      expect(mockFailingService.lastOwnerAddress, isNull);

      // Verify Popup Notification is displayed
      expect(find.text('Internet Connection Required'), findsOneWidget);
      expect(
        find.text('An active internet connection is required to complete pharmacy registration. We could not reach the registration service.'),
        findsOneWidget,
      );
      expect(find.text('Please check your internet connection and try again.'), findsOneWidget);
      expect(find.text('Retry Registration'), findsOneWidget);
      expect(find.text('Close'), findsOneWidget);

      // Verify no API endpoints or technical URLs are disclosed to the user inside the dialog
      final dialogFinder = find.byType(AlertDialog);
      expect(find.descendant(of: dialogFinder, matching: find.textContaining('http://')), findsNothing);
      expect(find.descendant(of: dialogFinder, matching: find.textContaining('https://')), findsNothing);
      expect(find.descendant(of: dialogFinder, matching: find.textContaining('127.0.0.1')), findsNothing);
      expect(find.descendant(of: dialogFinder, matching: find.textContaining('/api/v1')), findsNothing);
      expect(find.descendant(of: dialogFinder, matching: find.textContaining('Proceed Offline Only')), findsNothing);
    });

    testWidgets('Submits entered Bangla and optional Opening Hours & Owner Address values when provided', (tester) async {
      tester.view.physicalSize = const Size(1920, 1080);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final mockFailingService = _FailingCloudLicenseService(
        isConnection: true,
        errorMessage: 'Network error',
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            cloudLicenseServiceProvider.overrideWithValue(mockFailingService),
          ],
          child: const MaterialApp(
            home: InitialSetupScreen(),
          ),
        ),
      );

      await tester.pumpAndSettle();

      final fields = find.byType(TextFormField);
      await tester.enterText(fields.at(1), 'স্মার্ট ফার্মেসি');
      await tester.enterText(fields.at(5), '৭৪২ এভারগ্রিন টেরেস, ঢাকা');
      await tester.enterText(fields.at(8), '8:00AM-1:00PM, 2:00PM-5:00PM');
      await tester.enterText(fields.at(9), 'Dr. John Doe');
      await tester.enterText(fields.at(10), '+880 1711-000000');
      await tester.enterText(fields.at(12), 'Dhanmondi R/A, Dhaka');
      await tester.enterText(fields.at(13), 'owner');
      await tester.enterText(fields.at(14), 'password123');
      await tester.enterText(fields.at(15), 'password123');

      await tester.tap(find.text('Complete Setup & Register'));
      await tester.pumpAndSettle();

      expect(mockFailingService.lastPharmacyNameBn, equals('স্মার্ট ফার্মেসি'));
      expect(mockFailingService.lastPharmacyAddressBn, equals('৭৪২ এভারগ্রিন টেরেস, ঢাকা'));
      expect(mockFailingService.lastOpeningHours, equals('8:00AM-1:00PM, 2:00PM-5:00PM'));
      expect(mockFailingService.lastOwnerAddress, equals('Dhanmondi R/A, Dhaka'));
    });

    testWidgets('Validates owner email format when provided', (tester) async {
      tester.view.physicalSize = const Size(1920, 1080);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final mockFailingService = _FailingCloudLicenseService(
        isConnection: true,
        errorMessage: 'Network error',
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            cloudLicenseServiceProvider.overrideWithValue(mockFailingService),
          ],
          child: const MaterialApp(
            home: InitialSetupScreen(),
          ),
        ),
      );

      await tester.pumpAndSettle();

      final fields = find.byType(TextFormField);
      await tester.enterText(fields.at(9), 'Dr. John Doe');
      await tester.enterText(fields.at(10), '+880 1711-000000');
      await tester.enterText(fields.at(11), 'invalid-email');
      await tester.enterText(fields.at(13), 'owner');
      await tester.enterText(fields.at(14), 'password123');
      await tester.enterText(fields.at(15), 'password123');

      await tester.tap(find.text('Complete Setup & Register'));
      await tester.pumpAndSettle();

      expect(find.text('Enter a valid email address'), findsOneWidget);
      expect(mockFailingService.lastPharmacyNameBn, isNull);
    });
  });
}
