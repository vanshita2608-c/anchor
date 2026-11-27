import 'package:anchor/core/services/on_device_scanner.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Indian passport: number, name from surname/given name, expiry, category', () {
    final r = DocumentFieldParser.parse([
      'REPUBLIC OF INDIA',
      'Type/Type P',
      'Passport No. Z1234567',
      'Surname',
      'MEHTA',
      'Given Name(s)',
      'RIYA',
      'Date of Birth 14/02/1998',
      'Date of Issue 03/05/2021',
      'Date of Expiry',
      '02/05/2031',
    ]);
    expect(r.category, 'Identity');
    expect(r.title, 'Passport (Riya Mehta)');
    expect(r.documentNumber, 'Z1234567');
    expect(r.holderName, 'Riya Mehta');
    expect(r.expiryDate, '2 May 2031');
    expect(r.issueDate, '3 May 2021');
  });

  test('PAN card number is recognised by its format', () {
    final r = DocumentFieldParser.parse(['INCOME TAX DEPARTMENT', 'GOVT. OF INDIA', 'Permanent Account Number', 'ABCPM1234Q', 'Name', 'ARJUN MEHTA']);
    expect(r.title, startsWith('PAN Card'));
    expect(r.documentNumber, 'ABCPM1234Q');
    expect(r.holderName, 'Arjun Mehta');
    expect(r.expiryDate, isNull, reason: 'PAN cards do not expire');
  });

  test('insurance policy: labelled number, "valid till" with a month name', () {
    final r = DocumentFieldParser.parse([
      'HDFC ERGO General Insurance',
      'Policy Number: 2856/12345678/00/000',
      'Policy Holder: Riya Mehta',
      'Period of insurance valid till 14 Feb 2027',
      'Premium Rs 12,500',
    ]);
    expect(r.category, 'Financial & Legal');
    expect(r.title, 'Insurance Policy');
    expect(r.documentNumber, '2856/12345678/00/000');
    expect(r.holderName, 'Riya Mehta');
    expect(r.expiryDate, '14 Feb 2027');
  });

  test('Aadhaar number with spaces, and no false expiry from the birth date', () {
    final r = DocumentFieldParser.parse(['Government of India', 'Riya Mehta', 'DOB: 14/02/1998', '2345 6789 0123', 'Aadhaar - Aam Aadmi ka Adhikar']);
    expect(r.title, startsWith('Aadhaar Card'));
    expect(r.documentNumber, '2345 6789 0123');
    expect(r.expiryDate, isNull);
  });

  test('impossible dates like 31/02 are ignored', () {
    final r = DocumentFieldParser.parse(['Warranty card', 'Valid until 31/02/2030', 'Model X100']);
    expect(r.expiryDate, isNull);
    expect(r.category, 'Household');
  });
}
