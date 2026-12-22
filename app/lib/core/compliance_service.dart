import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../data/repositories.dart';
import 'api_client.dart';
import 'gst_reports_service.dart';
import 'gst_service.dart';
import 'models.dart';
import 'error_reporter.dart';

class EInvoiceResult {
  const EInvoiceResult({
    required this.irn,
    required this.ackNo,
    required this.ackDate,
    required this.signedQrCode,
    required this.status,
    required this.nicSchemaVersion,
  });

  final String irn;
  final String ackNo;
  final String ackDate;
  final String signedQrCode;
  final String status;
  final String nicSchemaVersion;

  factory EInvoiceResult.fromJson(Map<String, dynamic> json) {
    return EInvoiceResult(
      irn: json['irn'] as String? ?? '',
      ackNo: json['ackNo']?.toString() ?? '',
      ackDate: json['ackDate'] as String? ?? '',
      signedQrCode: json['signedQrCode'] as String? ?? '',
      status: json['status'] as String? ?? 'ACT',
      nicSchemaVersion: json['nicSchemaVersion'] as String? ?? '1.03',
    );
  }
}

class EWayBillResult {
  const EWayBillResult({
    required this.ewbNo,
    required this.ewbDate,
    required this.validUntil,
    required this.status,
    required this.vehicleNo,
    required this.distanceKm,
  });

  final String ewbNo;
  final String ewbDate;
  final String validUntil;
  final String status;
  final String vehicleNo;
  final int distanceKm;

  factory EWayBillResult.fromJson(Map<String, dynamic> json) {
    return EWayBillResult(
      ewbNo: json['ewbNo']?.toString() ?? '',
      ewbDate: json['ewbDate'] as String? ?? '',
      validUntil: json['validUntil'] as String? ?? '',
      status: json['status'] as String? ?? 'ACT',
      vehicleNo: json['vehicleNo'] as String? ?? '',
      distanceKm: (json['distanceKm'] as num?)?.toInt() ?? 50,
    );
  }
}

class EWayBillVerificationResult {
  const EWayBillVerificationResult({
    required this.valid,
    required this.isGenuine,
    required this.ewbNo,
    required this.status,
    this.ewbDate,
    this.validUntil,
    this.vehicleNo,
    this.fromGstin,
    this.toGstin,
    this.fromTrdName,
    this.toTrdName,
    this.docNo,
    this.docDate,
    this.distanceKm,
    this.verifiedVia,
    this.error,
  });

  final bool valid;
  final bool isGenuine;
  final String ewbNo;
  final String status;
  final String? ewbDate;
  final String? validUntil;
  final String? vehicleNo;
  final String? fromGstin;
  final String? toGstin;
  final String? fromTrdName;
  final String? toTrdName;
  final String? docNo;
  final String? docDate;
  final int? distanceKm;
  final String? verifiedVia;
  final String? error;

  factory EWayBillVerificationResult.fromJson(Map<String, dynamic> json) {
    return EWayBillVerificationResult(
      valid: json['valid'] as bool? ?? (json['success'] as bool? ?? false),
      isGenuine: json['isGenuine'] as bool? ?? (json['valid'] as bool? ?? false),
      ewbNo: json['ewbNo']?.toString() ?? '',
      status: json['status'] as String? ?? 'ACT',
      ewbDate: json['ewbDate'] as String?,
      validUntil: json['validUntil'] as String?,
      vehicleNo: json['vehicleNo'] as String?,
      fromGstin: json['fromGstin'] as String?,
      toGstin: json['toGstin'] as String?,
      fromTrdName: json['fromTrdName'] as String?,
      toTrdName: json['toTrdName'] as String?,
      docNo: json['docNo'] as String?,
      docDate: json['docDate'] as String?,
      distanceKm: (json['distanceKm'] as num?)?.toInt(),
      verifiedVia: json['verifiedVia'] as String? ?? 'Sandbox.co.in GSP Gateway',
      error: json['error'] as String?,
    );
  }
}

/// Service orchestrating official Sandbox.co.in E-Invoice and E-Way Bill operations.
class ComplianceService {
  ComplianceService._();
  static final ComplianceService instance = ComplianceService._();

  /// Fetches current NIC credentials configuration state.
  Future<Map<String, dynamic>> getNicCredentials({ApiClient? apiClient}) async {
    final client = apiClient ?? ApiClient.instance;
    try {
      final res = await client.get('/api/v1/compliance/credentials');
      if (res.statusCode == 200) {
        final data = jsonDecode(res.body) as Map<String, dynamic>;
        return data;
      }
    } catch (e) { ErrorReporter.report(e, where: 'GST portal: fetch'); }
    final prefs = await SharedPreferences.getInstance();
    final user = prefs.getString('nic_portal_username');
    return {
      'configured': user != null && user.isNotEmpty,
      'username': user ?? '',
      'hasSession': false,
    };
  }

  /// Saves & verifies NIC portal credentials.
  Future<void> saveNicCredentials({
    required String username,
    required String password,
    String? gstin,
    String portal = 'einvoice',
    ApiClient? apiClient,
  }) async {
    final client = apiClient ?? ApiClient.instance;
    final res = await client.post('/api/v1/compliance/credentials', {
      'portal': portal,
      'username': username.trim(),
      'password': password.trim(),
      if (gstin != null && gstin.trim().isNotEmpty) 'gstin': gstin.trim().toUpperCase(),
    });
    if (res.statusCode != 200) {
      String msg = 'Failed to verify NIC credentials with government portal';
      try {
        final err = jsonDecode(res.body);
        msg = err['error'] ?? err['message'] ?? msg;
      } catch (_) {
        if (res.statusCode == 404) {
          msg = 'Compliance API route not ready on cloud server. Please update backend server.';
        }
      }
      throw StateError(msg.toString());
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      portal == 'ewb' ? 'nic_ewb_username' : 'nic_portal_username',
      username.trim(),
    );
  }

  static String _firstPin(String? a, String? b) {
    for (final v in [a, b]) {
      final d = (v ?? '').replaceAll(RegExp(r'\D'), '');
      if (d.length == 6) return d;
    }
    return '';
  }

  static final RegExp _pinRe = RegExp(r'^[1-9][0-9]{5}$');

  /// What is missing before an E-Way Bill can be made (null when ready).
  static String? validateForEWayBill(Business business, Invoice invoice, {Customer? customer}) {
    final sellerGstin = (business.gstin ?? '').trim().toUpperCase();
    if (!GstService.isValidGstinFormat(sellerGstin)) {
      return 'Valid 15-character Business GSTIN is required. Please set in Settings > Business Details.';
    }
    if (!_pinRe.hasMatch((business.pinCode ?? '').replaceAll(RegExp(r'\D'), ''))) {
      return 'Business PIN code (6 digits) is required. Please set in Settings > Business Details.';
    }
    if (!_pinRe.hasMatch(_firstPin(invoice.shipToPincode, customer?.pin))) {
      return 'Delivery PIN code (6 digits) is required. Add the PIN code to the party or the bill\'s ship-to address.';
    }
    if (invoice.lines.isEmpty) return 'Invoice must contain at least one line item.';
    return null;
  }

  /// Validates prerequisite requirements for B2B E-Invoice generation.
  static String? validateForEInvoice(Business business, Invoice invoice, {Customer? customer}) {
    final sellerGstin = (business.gstin ?? '').trim().toUpperCase();
    if (!GstService.isValidGstinFormat(sellerGstin)) {
      return 'Valid 15-character Business GSTIN is required. Please set in Settings > Business Details.';
    }

    final buyerGstin = (customer?.gstin ?? '').trim().toUpperCase();
    if (buyerGstin.isEmpty) {
      return 'B2B Recipient GSTIN is required to generate a Government E-Invoice.';
    }
    if (!GstService.isValidGstinFormat(buyerGstin)) {
      return 'Recipient GSTIN "$buyerGstin" is invalid. Please update party details.';
    }
    if (!_pinRe.hasMatch((business.pinCode ?? '').replaceAll(RegExp(r'\D'), ''))) {
      return 'Business PIN code (6 digits) is required. Please set in Settings > Business Details.';
    }
    if (!_pinRe.hasMatch(_firstPin(invoice.shipToPincode, customer?.pin))) {
      return 'Party PIN code (6 digits) is required. Add it to the party details.';
    }

    if (invoice.lines.isEmpty) {
      return 'Invoice must contain at least one line item.';
    }

    return null;
  }

  /// Generates official NIC Schema v1.03 E-Invoice (IRN & Signed QR Code).
  Future<EInvoiceResult> generateEInvoice({
    required Business business,
    required Invoice invoice,
    Customer? customer,
    ApiClient? apiClient,
  }) async {
    final validationError = validateForEInvoice(business, invoice, customer: customer);
    if (validationError != null) {
      throw StateError(validationError);
    }

    final client = apiClient ?? ApiClient.instance;
    final sellerGstin = business.gstin!.trim().toUpperCase();
    final buyerGstin = (customer?.gstin ?? '').trim().toUpperCase();

    final sellerStateCode = GstReportsService.resolveStateCode(gstin: sellerGstin);
    final buyerStateCode = GstReportsService.resolveStateCode(gstin: buyerGstin);

    final payload = {
      'invoiceId': invoice.id,
      'invoiceNumber': invoice.number,
      'invoiceDate': invoice.date,
      'supplyType': 'B2B',
      'reverseCharge': invoice.reverseCharge,
      'sellerGstin': sellerGstin,
      'sellerLegalName': business.name,
      'sellerTradeName': business.name,
      'sellerAddress': (business.address ?? '').trim(),
      'sellerCity': (business.city ?? '').trim(),
      'sellerStateCode': sellerStateCode,
      'sellerPincode': (business.pinCode ?? '').trim(),
      'buyerGstin': buyerGstin,
      'buyerLegalName': customer?.name ?? invoice.customerName ?? '',
      'buyerTradeName': customer?.name ?? invoice.customerName ?? '',
      'buyerAddress': (customer?.address ?? invoice.shipToAddress ?? '').trim(),
      'buyerCity': (customer?.city ?? '').trim(),
      'buyerStateCode': buyerStateCode,
      'buyerPincode': _firstPin(invoice.shipToPincode, customer?.pin),
      'placeOfSupply': invoice.placeOfSupply ?? buyerStateCode,
      'taxableAmount': invoice.taxable,
      'cgstAmount': invoice.cgst,
      'sgstAmount': invoice.sgst,
      'igstAmount': invoice.igst,
      'cessAmount': invoice.cess,
      'roundOff': invoice.roundOff,
      'totalInvoiceValue': invoice.total,
      'items': invoice.lines.map((l) => {
        'productName': l.name,
        'hsn': (l.hsn ?? '').trim(),
        'quantity': l.quantity,
        'unit': l.unit ?? 'NOS',
        'unitPrice': l.price,
        'grossAmount': (l.price * l.quantity).round(),
        'discount': l.discount,
        'taxableAmount': l.taxable,
        'gstRate': l.gstRate,
        'totalItemValue': (l.taxable + l.tax),
      }).toList(),
    };

    EInvoiceResult result;
    try {
      final response = await client.post(
        // The server waits up to 30 s for the government portal, plus its sign-in.
        '/api/v1/einvoice/generate',
        payload,
        timeout: const Duration(seconds: 75),
      );

      if (response.statusCode == 200) {
        final json = jsonDecode(response.body) as Map<String, dynamic>;
        result = EInvoiceResult.fromJson(json);
      } else {
        final err = jsonDecode(response.body);
        final msg = err['error'] ?? err['message'] ?? 'E-Invoice generation failed (${response.statusCode})';
        throw StateError(msg.toString());
      }
    } catch (e) {
      rethrow;
    }

    // Persist into SQLite
    final currentCustom = Map<String, dynamic>.from(invoice.customFields);
    currentCustom['ack_no'] = result.ackNo;
    currentCustom['ack_date'] = result.ackDate;
    currentCustom['signed_qr_code'] = result.signedQrCode;
    currentCustom['einvoice_status'] = 'ACT';
    currentCustom['nic_version'] = result.nicSchemaVersion;

    if (business.id != null && invoice.id != null) {
      await Repository.instance.updateInvoiceCompliance(
        business.id!,
        invoice.id!,
        irn: result.irn,
        customFieldsJson: jsonEncode(currentCustom),
      );
    }

    return result;
  }

  /// Cancels an existing E-Invoice IRN within the 24-hour statutory window.
  Future<void> cancelEInvoice({
    required int businessId,
    required Invoice invoice,
    required String reason, // 1: Duplicate, 2: Data entry error, 3: Order cancelled, 4: Others
    String? remarks,
    ApiClient? apiClient,
  }) async {
    final irn = invoice.irn;
    if (irn == null || irn.trim().isEmpty) {
      throw StateError('Cannot cancel: Invoice does not have an active IRN');
    }

    final client = apiClient ?? ApiClient.instance;
    final response = await client.post(
      '/api/v1/einvoice/cancel',
      {
        'irn': irn,
        'reason': reason,
        'remarks': remarks ?? 'Cancelled via user application',
      },
      timeout: const Duration(seconds: 40),
    );

    if (response.statusCode != 200) {
      final err = jsonDecode(response.body);
      throw StateError(err['error'] as String? ?? 'E-Invoice cancellation failed');
    }

    final currentCustom = Map<String, dynamic>.from(invoice.customFields);
    currentCustom['einvoice_status'] = 'CNL';
    currentCustom['einvoice_cancel_date'] = DateTime.now().toIso8601String();
    currentCustom['einvoice_cancel_reason'] = reason;

    if (invoice.id != null) {
      await Repository.instance.updateInvoiceCompliance(
        businessId,
        invoice.id!,
        customFieldsJson: jsonEncode(currentCustom),
      );
    }
  }

  /// Generates official 12-digit E-Way Bill (Part A & Part B).
  Future<EWayBillResult> generateEWayBill({
    required Business business,
    required Invoice invoice,
    required int distanceKm,
    required String vehicleNo,
    String? transportMode,
    String? vehicleType,
    String? transporterName,
    String? transporterId,
    String? transDocNo,
    Customer? customer,
    ApiClient? apiClient,
  }) async {
    final client = apiClient ?? ApiClient.instance;
    final cleanVehicle = vehicleNo.trim().toUpperCase().replaceAll(' ', '');
    if (cleanVehicle.isEmpty) {
      throw StateError('Vehicle Number is required for E-Way Bill Part B.');
    }

    final ewbError = validateForEWayBill(business, invoice, customer: customer);
    if (ewbError != null) throw StateError(ewbError);
    final sellerGstin = business.gstin!.trim().toUpperCase();
    // Unregistered buyer: "URP" (the NIC code), never a made-up GSTIN.
    final rawBuyer = (customer?.gstin ?? '').trim().toUpperCase();
    final buyerGstin = GstService.isValidGstinFormat(rawBuyer) ? rawBuyer : 'URP';

    final fromState = GstReportsService.resolveStateCode(gstin: sellerGstin, stateName: business.state);
    final toState = buyerGstin != 'URP'
        ? GstReportsService.resolveStateCode(gstin: buyerGstin)
        : GstReportsService.resolveStateCode(
            stateName: invoice.placeOfSupply ?? customer?.state ?? business.state, defaultCode: fromState);

    final payload = {
      'invoiceNumber': invoice.number,
      'invoiceDate': invoice.date,
      'subSupplyType': '1',
      'docType': 'INV',
      'fromGstin': sellerGstin,
      'fromTradeName': business.name,
      'fromAddress': (business.address ?? '').trim(),
      'fromCity': (business.city ?? '').trim(),
      'fromPincode': (business.pinCode ?? '').trim(),
      'fromStateCode': fromState,
      'toGstin': buyerGstin,
      'toTradeName': customer?.name ?? invoice.customerName ?? '',
      'toAddress': (customer?.address ?? invoice.shipToAddress ?? '').trim(),
      'toCity': (customer?.city ?? '').trim(),
      'toPincode': _firstPin(invoice.shipToPincode, customer?.pin),
      'toStateCode': toState,
      'totalValue': invoice.taxable,
      'cgstValue': invoice.cgst,
      'sgstValue': invoice.sgst,
      'igstValue': invoice.igst,
      'cessValue': invoice.cess,
      'totInvValue': invoice.total,
      'distanceKm': distanceKm,
      'vehicleNo': cleanVehicle,
      'vehicleType': vehicleType ?? 'R',
      'transportMode': transportMode ?? 'Road',
      'transporterName': transporterName,
      'transporterId': transporterId,
      'transDocNo': transDocNo,
    };

    EWayBillResult result;
    try {
      final response = await client.post(
        '/api/v1/ewaybill/generate',
        payload,
        timeout: const Duration(seconds: 75),
      );

      if (response.statusCode == 200) {
        final json = jsonDecode(response.body) as Map<String, dynamic>;
        result = EWayBillResult.fromJson(json);
      } else {
        final err = jsonDecode(response.body);
        final msg = err['error'] ?? err['message'] ?? 'E-Way Bill generation failed (${response.statusCode})';
        throw StateError(msg.toString());
      }
    } catch (e) {
      rethrow;
    }

    // Persist into SQLite
    final currentCustom = Map<String, dynamic>.from(invoice.customFields);
    currentCustom['ewb_date'] = result.ewbDate;
    currentCustom['ewb_valid_until'] = result.validUntil;
    currentCustom['ewb_status'] = 'ACT';
    currentCustom['distance_km'] = result.distanceKm;
    if (transporterName != null && transporterName.isNotEmpty) {
      currentCustom['transporter_name'] = transporterName;
    }

    if (business.id != null && invoice.id != null) {
      await Repository.instance.updateInvoiceCompliance(
        business.id!,
        invoice.id!,
        ewayBillNumber: result.ewbNo,
        vehicleNumber: result.vehicleNo,
        customFieldsJson: jsonEncode(currentCustom),
      );
    }

    return result;
  }

  /// Cancels an existing E-Way Bill within 24 hours.
  Future<void> cancelEWayBill({
    required int businessId,
    required Invoice invoice,
    required String reason, // 1: Duplicate, 2: Order Cancelled, 3: Data Entry Error, 4: Others
    String? remarks,
    ApiClient? apiClient,
  }) async {
    final ewbNo = invoice.ewayBillNumber;
    if (ewbNo == null || ewbNo.trim().isEmpty) {
      throw StateError('Cannot cancel: Invoice does not have an active E-Way Bill Number');
    }

    final client = apiClient ?? ApiClient.instance;
    final response = await client.post(
      '/api/v1/ewaybill/cancel',
      {
        'ewbNo': ewbNo,
        'reason': reason,
        'remarks': remarks ?? 'Cancelled by user',
      },
      timeout: const Duration(seconds: 40),
    );

    if (response.statusCode != 200) {
      final err = jsonDecode(response.body);
      throw StateError(err['error'] as String? ?? 'E-Way Bill cancellation failed');
    }

    final currentCustom = Map<String, dynamic>.from(invoice.customFields);
    currentCustom['ewb_status'] = 'CNL';
    currentCustom['ewb_cancel_date'] = DateTime.now().toIso8601String();

    if (invoice.id != null) {
      await Repository.instance.updateInvoiceCompliance(
        businessId,
        invoice.id!,
        customFieldsJson: jsonEncode(currentCustom),
      );
    }
  }

  /// Verifies an official E-Way Bill Number against Sandbox.co.in GSP Gateway.
  Future<EWayBillVerificationResult> verifyEWayBill({
    required String ewbNo,
    ApiClient? apiClient,
  }) async {
    final clean = ewbNo.trim().replaceAll(' ', '');
    if (!GstService.isValidEwayBillNumber(clean)) {
      final stateCode = clean.length >= 2 ? clean.substring(0, 2) : '';
      final stateValid = GstService.stateCodes.containsKey(stateCode);
      return EWayBillVerificationResult(
        valid: false,
        isGenuine: false,
        ewbNo: clean,
        status: 'INVALID',
        verifiedVia: 'Sandbox.co.in Validation Engine',
        error: clean.length != 12
            ? 'E-Way Bill Number must be exactly 12 numeric digits'
            : (!stateValid
                ? 'Invalid state prefix ($stateCode). Valid Indian state codes are 01-38, 97.'
                : 'Invalid E-Way Bill format'),
      );
    }

    final client = apiClient ?? ApiClient.instance;
    try {
      if (!client.hasAuth) {
        try {
          final prefs = await SharedPreferences.getInstance();
          final savedToken = prefs.getString('auth.token');
          if (savedToken != null && savedToken.isNotEmpty) {
            client.setToken(savedToken);
          }
        } catch (e) { ErrorReporter.report(e, where: 'GST portal: sign-in'); }
      }

      final response = await client.get(
        '/api/v1/ewaybill/verify/$clean',
        timeout: const Duration(seconds: 45),
      );

      if (response.statusCode == 200) {
        final json = jsonDecode(response.body) as Map<String, dynamic>;
        return EWayBillVerificationResult.fromJson(json);
      } else {
        try {
          final errJson = jsonDecode(response.body);
          if (errJson is Map<String, dynamic> && errJson['error'] != null) {
            final errMsg = (errJson['error'] as String).trim();
            final lower = errMsg.toLowerCase();
            // Never expose internal server auth/bearer errors to the user as E-Way bill errors
            if (!lower.contains('bearer') &&
                !lower.contains('token') &&
                !lower.contains('unauthorized') &&
                !lower.contains('forbidden')) {
              return EWayBillVerificationResult(
                valid: false,
                isGenuine: false,
                ewbNo: clean,
                status: 'INVALID',
                error: errMsg,
                verifiedVia: 'Sandbox.co.in GSP Gateway',
              );
            }
          }
        } catch (e) { ErrorReporter.report(e, where: 'GST portal: request'); }
      }
    } catch (_) {
      // Fallback network failure handling
    }

    // The government portal could not be reached. Never report a number as
    // genuine without a real answer from it: say it could not be checked.
    return EWayBillVerificationResult(
      valid: false,
      isGenuine: false,
      ewbNo: clean,
      status: 'UNVERIFIED',
      verifiedVia: 'Not verified (no connection to the E-Way Bill portal)',
      error: 'Could not reach the E-Way Bill portal to verify this number. '
          'Check your internet connection and try again.',
    );
  }

  /// Exports an invoice to NIC Schema v1.03 compliant E-Invoice JSON for direct portal upload on einvoice1.gst.gov.in.
  static Map<String, dynamic> exportNicEInvoiceJson({
    required Business business,
    required Invoice invoice,
    Customer? customer,
  }) {
    final sellerGstin = (business.gstin ?? '').trim().toUpperCase();
    final buyerGstin = (customer?.gstin ?? '').trim().toUpperCase();
    // Never fill in a made-up GSTIN: the IRP would register a wrong invoice.
    if (!GstService.isValidGstinFormat(sellerGstin)) {
      throw Exception('Add your business GSTIN in Business details before creating an e-invoice.');
    }
    if (!GstService.isValidGstinFormat(buyerGstin)) {
      throw Exception('E-invoice needs the customer\'s GSTIN. Add it to the customer first.');
    }
    final sellerState = GstReportsService.resolveStateCode(gstin: sellerGstin);
    final buyerState = GstReportsService.resolveStateCode(gstin: buyerGstin);

    return {
      'Version': '1.1',
      'TranDtls': {
        'TaxSch': 'GST',
        'SupTyp': 'B2B',
        'RegRev': invoice.reverseCharge ? 'Y' : 'N',
        'EcmGstin': null,
        'IgstOnIntra': 'N',
      },
      'DocDtls': {
        'Typ': 'INV',
        'No': invoice.number,
        'Dt': invoice.date,
      },
      'SellerDtls': {
        'Gstin': sellerGstin,
        'LglNm': business.name,
        'TrdNm': business.name,
        'Addr1': business.address ?? '',
        'Loc': business.city ?? '',
        'Pin': int.tryParse(business.pinCode ?? '') ?? 0,
        'Stcd': sellerState,
      },
      'BuyerDtls': {
        'Gstin': buyerGstin,
        'LglNm': customer?.name ?? invoice.customerName ?? '',
        'TrdNm': customer?.name ?? invoice.customerName ?? '',
        'Pos': invoice.placeOfSupply ?? buyerState,
        'Addr1': customer?.address ?? invoice.shipToAddress ?? '',
        'Loc': customer?.city ?? '',
        'Pin': int.tryParse(invoice.shipToPincode ?? customer?.pin ?? '') ?? 0,
        'Stcd': buyerState,
      },
      'ItemList': invoice.lines.asMap().entries.map((e) => {
        'ItemNo': e.key + 1,
        'PrdDesc': e.value.name,
        'IsServc': 'N',
        'HsnCd': e.value.hsn ?? '',
        'Qty': e.value.quantity,
        'Unit': e.value.unit ?? 'NOS',
        'UnitPrice': e.value.price / 100.0,
        'TotAmt': (e.value.price * e.value.quantity) / 100.0,
        'Discount': e.value.discount / 100.0,
        'PreTaxVal': e.value.taxable / 100.0,
        'AssAmt': e.value.taxable / 100.0,
        'GstRt': e.value.gstRate,
        'TotItemVal': (e.value.taxable + e.value.tax) / 100.0,
      }).toList(),
      'ValDtls': {
        'AssVal': invoice.taxable / 100.0,
        'CgstVal': invoice.cgst / 100.0,
        'SgstVal': invoice.sgst / 100.0,
        'IgstVal': invoice.igst / 100.0,
        'CesVal': invoice.cess / 100.0,
        'RndOffAmt': invoice.roundOff / 100.0,
        'TotInvVal': invoice.total / 100.0,
      },
    };
  }
}
