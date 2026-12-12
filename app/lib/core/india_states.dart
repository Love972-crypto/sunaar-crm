// Canonical Indian states + Union Territories with their 2-digit GST state codes
// (the same codes gst.js / place-of-supply uses). Used by the signup wizard's
// Step-1 state dropdown and anywhere a state picker is needed. Post-2020 list
// (25 Daman & Diu and 28 old-AP are retired; 26 merged DNH+DD, 37 new AP, 38 Ladakh).
class IndiaState {
  const IndiaState(this.code, this.name);

  /// 2-digit GST state code (e.g. '29' = Karnataka).
  final String code;
  final String name;
}

const List<IndiaState> kIndiaStates = [
  IndiaState('01', 'Jammu and Kashmir'),
  IndiaState('02', 'Himachal Pradesh'),
  IndiaState('03', 'Punjab'),
  IndiaState('04', 'Chandigarh'),
  IndiaState('05', 'Uttarakhand'),
  IndiaState('06', 'Haryana'),
  IndiaState('07', 'Delhi'),
  IndiaState('08', 'Rajasthan'),
  IndiaState('09', 'Uttar Pradesh'),
  IndiaState('10', 'Bihar'),
  IndiaState('11', 'Sikkim'),
  IndiaState('12', 'Arunachal Pradesh'),
  IndiaState('13', 'Nagaland'),
  IndiaState('14', 'Manipur'),
  IndiaState('15', 'Mizoram'),
  IndiaState('16', 'Tripura'),
  IndiaState('17', 'Meghalaya'),
  IndiaState('18', 'Assam'),
  IndiaState('19', 'West Bengal'),
  IndiaState('20', 'Jharkhand'),
  IndiaState('21', 'Odisha'),
  IndiaState('22', 'Chhattisgarh'),
  IndiaState('23', 'Madhya Pradesh'),
  IndiaState('24', 'Gujarat'),
  IndiaState('26', 'Dadra and Nagar Haveli and Daman and Diu'),
  IndiaState('27', 'Maharashtra'),
  IndiaState('29', 'Karnataka'),
  IndiaState('30', 'Goa'),
  IndiaState('31', 'Lakshadweep'),
  IndiaState('32', 'Kerala'),
  IndiaState('33', 'Tamil Nadu'),
  IndiaState('34', 'Puducherry'),
  IndiaState('35', 'Andaman and Nicobar Islands'),
  IndiaState('36', 'Telangana'),
  IndiaState('37', 'Andhra Pradesh'),
  IndiaState('38', 'Ladakh'),
];

/// Look up a state name by its GST code (e.g. for showing a stored value). Null if unknown.
String? indiaStateName(String? code) {
  if (code == null) return null;
  for (final s in kIndiaStates) {
    if (s.code == code) return s.name;
  }
  return null;
}
