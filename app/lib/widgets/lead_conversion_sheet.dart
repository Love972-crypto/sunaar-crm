import 'dart:math';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../core/date_format.dart';
import '../core/inr_format.dart';
import '../core/snackbars.dart';
import '../core/theme.dart';
import '../models/lead_conversion.dart';
import '../services/customer_api.dart';
import 'app_button.dart';
import 'app_searchable_select.dart';
import 'app_side_sheet.dart';
import 'app_text_field.dart';
import 'brand_date_range_picker.dart';
import 'form_section.dart';

// ============================================================================
// Conversion Details (20-Dec-2026, owner request) — "the bill" of a Won lead.
//
// The same form the old site had, field for field:
//   • Conversion type: Kitty / Purchase / Both
//   • always: Customer ID, the 10-digit mobile that ID was made with, Showroom
//   • Kitty / Both:    group no + account no + amount (one or more) and the enrolment date
//   • Purchase / Both: invoice number + amount (one or more) and the bill date (not after today)
//   • Bill URL (optional) — a link; the old site had no file upload either
// "Save conversion details" stays off until everything the chosen type needs is filled in, and
// the line above it says what is still missing. Totals are shown here but summed by the server.
// ============================================================================

/// Opens the form for one Won lead. Returns true when a conversion was saved.
Future<bool> showLeadConversionSheet(
  BuildContext context, {
  required String customerId,
  required String customerName,
  required List<ConversionShowroom> showrooms,
  int alreadyRecorded = 0,
  LeadConversion? previous,
  DateTime? purchaseClosedFrom,
}) async {
  final done = await showAppSideSheet<bool>(
    context,
    child: _LeadConversionSheet(
      customerId: customerId,
      customerName: customerName,
      showrooms: showrooms,
      alreadyRecorded: alreadyRecorded,
      previous: previous,
      purchaseClosedFrom: purchaseClosedFrom,
    ),
  );
  return done == true;
}

/// Right after a lead is moved to Won: open the Conversion Details form straight away, so the
/// bill is entered while the sale is fresh (the old site asked for it at the same moment).
/// Silent when it cannot be offered — the move itself already succeeded, and the lead's page
/// keeps a "Conversion history" section where it can be added later. Returns true when saved.
Future<bool> offerLeadConversion(
  BuildContext context, {
  required String customerId,
  required String customerName,
}) async {
  final api = context.read<CustomerApi>();
  final LeadConversions info;
  try {
    info = await api.getConversions(customerId);
  } catch (_) {
    return false;
  }
  if (!context.mounted || !info.canRecord) return false;
  // Purchases now arrive from the showroom billing by themselves: there is nothing to ask the
  // person for at the moment of Won (a kitty can still be added from the lead's page).
  if (info.purchaseClosedFrom != null) return false;
  return showLeadConversionSheet(
    context,
    customerId: customerId,
    customerName: customerName,
    showrooms: info.showrooms,
    alreadyRecorded: info.items.length,
    previous: info.items.isEmpty ? null : info.items.last,
  );
}

/// What the form still needs before it can be saved, in the order the fields appear.
/// Empty when it is complete. Pure, so the rules are testable without the widget.
@visibleForTesting
List<String> conversionFormMissing({
  required String type,
  required String storeCustomerId,
  required String mobile,
  required String? showroomId,
  required List<({String groupNo, String accountNo, String amount})> kitty,
  required DateTime? kittyDate,
  required List<({String number, String amount})> invoices,
  required DateTime? billDate,
  required String billUrl,
  DateTime? purchaseClosedFrom,
}) {
  final missing = <String>[];
  if (storeCustomerId.trim().isEmpty) missing.add('Customer ID');
  if (!RegExp(r'^[0-9]{10}$').hasMatch(mobile.trim())) {
    missing.add('10-digit mobile');
  }
  if (showroomId == null || showroomId.isEmpty) missing.add('Showroom');
  bool positive(String s) => (double.tryParse(s.trim()) ?? 0) > 0;
  if (type == 'kitty' || type == 'both') {
    if (kitty.any((k) => k.groupNo.trim().isEmpty)) {
      missing.add('Kitty group no');
    }
    if (kitty.any((k) => k.accountNo.trim().isEmpty)) {
      missing.add('Kitty account no');
    }
    if (kitty.any((k) => !positive(k.amount))) missing.add('Kitty amount');
    if (kittyDate == null) missing.add('Kitty enrolment date');
  }
  if (type == 'purchase' || type == 'both') {
    if (invoices.any((i) => i.number.trim().isEmpty)) {
      missing.add('Invoice number');
    }
    if (invoices.any((i) => !positive(i.amount))) {
      missing.add('Purchase amount');
    }
    final numbers = [for (final i in invoices) i.number.trim().toLowerCase()];
    if (numbers.toSet().length != numbers.length) {
      missing.add('Different invoice numbers');
    }
    if (billDate == null) {
      missing.add('Bill date');
    } else if (purchaseClosedFrom != null &&
        !billDate.isBefore(purchaseClosedFrom)) {
      // From that day the bill arrives from the showroom billing by itself.
      missing.add('A bill date before ${formatDate(purchaseClosedFrom)}');
    }
  }
  final url = billUrl.trim();
  if (url.isNotEmpty) {
    final uri = Uri.tryParse(url);
    final ok =
        uri != null &&
        (uri.scheme == 'http' || uri.scheme == 'https') &&
        uri.host.isNotEmpty;
    if (!ok) missing.add('A full Bill URL (https://…)');
  }
  return missing;
}

class _KittyRow {
  final group = TextEditingController();
  final account = TextEditingController();
  final amount = TextEditingController();
  void dispose() {
    group.dispose();
    account.dispose();
    amount.dispose();
  }
}

class _InvoiceRow {
  final number = TextEditingController();
  final amount = TextEditingController();
  void dispose() {
    number.dispose();
    amount.dispose();
  }
}

class _LeadConversionSheet extends StatefulWidget {
  const _LeadConversionSheet({
    required this.customerId,
    required this.customerName,
    required this.showrooms,
    required this.alreadyRecorded,
    this.previous,
    this.purchaseClosedFrom,
  });

  /// Staff, once the showroom billing link is on: purchases dated from this day come from the
  /// billing by themselves, so the form starts on Kitty and refuses such a bill date.
  final DateTime? purchaseClosedFrom;

  final String customerId;
  final String customerName;
  final List<ConversionShowroom> showrooms;
  final int alreadyRecorded;

  /// The lead's latest conversion, when there is one: the same customer keeps the same
  /// Customer ID, mobile and (usually) showroom, so those start filled in and stay editable.
  final LeadConversion? previous;

  @override
  State<_LeadConversionSheet> createState() => _LeadConversionSheetState();
}

class _LeadConversionSheetState extends State<_LeadConversionSheet> {
  static const _maxRows = 20;
  static final _amountFormat = [
    FilteringTextInputFormatter.allow(RegExp(r'^\d{0,10}(\.\d{0,2})?')),
  ];

  String _type = 'purchase';
  final _customerId = TextEditingController();
  final _mobile = TextEditingController();
  String? _showroomId;
  final List<_KittyRow> _kitty = [_KittyRow()];
  DateTime? _kittyDate;
  final List<_InvoiceRow> _invoices = [_InvoiceRow()];
  DateTime? _billDate;
  final _billUrl = TextEditingController();
  bool _working = false;

  // One key for the life of the sheet, so a double tap / retry can never save the bill twice.
  late final String _idemKey =
      'conv-${DateTime.now().microsecondsSinceEpoch}-${Random().nextInt(0x7fffffff)}';

  bool get _hasKitty => _type == 'kitty' || _type == 'both';
  bool get _hasPurchase => _type == 'purchase' || _type == 'both';

  @override
  void initState() {
    super.initState();
    final previous = widget.previous;
    if (previous != null) {
      _customerId.text = previous.storeCustomerId;
      _mobile.text = previous.customerMobile;
      // Only if that showroom is still open (it is gone from the list once deactivated).
      if (widget.showrooms.any((s) => s.id == previous.branchId)) {
        _showroomId = previous.branchId;
      }
    }
    // One showroom → nothing to choose.
    if (widget.showrooms.length == 1) _showroomId = widget.showrooms.first.id;
    if (widget.purchaseClosedFrom != null) _type = 'kitty';
  }

  @override
  void dispose() {
    _customerId.dispose();
    _mobile.dispose();
    _billUrl.dispose();
    for (final r in _kitty) {
      r.dispose();
    }
    for (final r in _invoices) {
      r.dispose();
    }
    super.dispose();
  }

  void _changed() => setState(() {});

  List<String> get _missing => conversionFormMissing(
    type: _type,
    storeCustomerId: _customerId.text,
    mobile: _mobile.text,
    showroomId: _showroomId,
    kitty: [
      for (final r in _kitty)
        (
          groupNo: r.group.text,
          accountNo: r.account.text,
          amount: r.amount.text,
        ),
    ],
    kittyDate: _kittyDate,
    invoices: [
      for (final r in _invoices) (number: r.number.text, amount: r.amount.text),
    ],
    billDate: _billDate,
    billUrl: _billUrl.text,
    purchaseClosedFrom: widget.purchaseClosedFrom,
  );

  static double _sum(Iterable<TextEditingController> amounts) {
    // Paise, so 0.1 + 0.2 shows 0.30 and not 0.30000000000000004.
    var paise = 0;
    for (final c in amounts) {
      paise += ((double.tryParse(c.text.trim()) ?? 0) * 100).round();
    }
    return paise / 100;
  }

  Future<void> _pickDate({required bool bill}) async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final picked = await showBrandDatePicker(
      context,
      firstDate: DateTime(today.year - 5),
      // A bill cannot be dated after today; an enrolment may be a little ahead.
      lastDate: bill ? today : today.add(const Duration(days: 365)),
      initial: (bill ? _billDate : _kittyDate) ?? today,
      title: bill ? 'Bill date' : 'Kitty enrolment date',
    );
    if (picked == null || !mounted) return;
    setState(() {
      if (bill) {
        _billDate = picked;
      } else {
        _kittyDate = picked;
      }
    });
  }

  Future<void> _save() async {
    if (_missing.isNotEmpty || _working) return;
    final api = context.read<CustomerApi>();
    setState(() => _working = true);
    try {
      await api.addConversion(
        widget.customerId,
        NewLeadConversion(
          type: _type,
          storeCustomerId: _customerId.text,
          customerMobile: _mobile.text,
          branchId: _showroomId!,
          // Only the chosen type's rows: the other section is hidden and its row is blank.
          kittyEntries: [
            if (_hasKitty)
              for (final r in _kitty)
                KittyEntry(
                  groupNo: r.group.text.trim(),
                  accountNo: r.account.text.trim(),
                  amount: double.parse(r.amount.text.trim()),
                ),
          ],
          kittyEnrolmentDate: _hasKitty ? _kittyDate : null,
          invoices: [
            if (_hasPurchase)
              for (final r in _invoices)
                ConversionInvoice(
                  number: r.number.text.trim(),
                  amount: double.parse(r.amount.text.trim()),
                ),
          ],
          billDate: _hasPurchase ? _billDate : null,
          billUrl: _billUrl.text,
        ),
        idempotencyKey: _idemKey,
      );
      if (!mounted) return;
      AppSnack.success(context, 'Conversion details saved.');
      Navigator.of(context).pop(true);
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() => _working = false);
      AppSnack.error(context, _errorText(e));
    } catch (_) {
      if (!mounted) return;
      setState(() => _working = false);
      AppSnack.error(context, 'Could not save the conversion details.');
    }
  }

  static String _errorText(DioException e) {
    final data = e.response?.data;
    final code = data is Map ? '${data['error'] ?? ''}' : '';
    return switch (code) {
      'lead_not_won' => 'This lead is not Won yet. Move it to Won first.',
      'invalid_showroom' =>
        'That showroom is no longer available. Choose another one.',
      'bill_date_in_future' => 'The bill date cannot be after today.',
      'purchase_comes_from_erp' =>
        'Purchase bills now come from the showroom billing by themselves. Only a Kitty can be added here.',
      'conversions_unavailable' =>
        'Conversion details are not switched on for this workspace yet.',
      'not_found' => 'You no longer have access to this lead.',
      'invalid_body' =>
        'Some details are not valid. Check the form and try again.',
      _ => 'Could not save the conversion details.',
    };
  }

  // ── pieces ────────────────────────────────────────────────────────────────
  Widget _dateButton({
    required Key key,
    required String label,
    required DateTime? value,
    required VoidCallback onPressed,
  }) => AppButton(
    key: key,
    label: value == null
        ? label
        : '${label.replaceAll(' *', '')}: ${formatDate(value)}',
    icon: Icons.event_outlined,
    variant: AppButtonVariant.secondary,
    keepLabelOnMobile: true,
    fullWidth: true,
    onPressed: onPressed,
  );

  Widget _totalLine(String label, double total) => Padding(
    padding: const EdgeInsets.only(top: AppSpacing.sm),
    child: Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(
          label,
          style: TextStyle(
            color: context.colors.textSecondary,
            fontWeight: FontWeight.w700,
          ),
        ),
        Text(
          '₹${inr(total)}',
          style: TextStyle(
            color: context.colors.textPrimary,
            fontWeight: FontWeight.w800,
          ),
        ),
      ],
    ),
  );

  Widget _removeButton(String tooltip, VoidCallback onPressed) => IconButton(
    tooltip: tooltip,
    icon: const Icon(Icons.delete_outline),
    color: context.colors.textSecondary,
    onPressed: onPressed,
  );

  Widget _rowHeader(
    String title, {
    VoidCallback? onRemove,
    String? removeTip,
  }) => Row(
    children: [
      Expanded(
        child: Text(
          title,
          style: TextStyle(
            color: context.colors.textSecondary,
            fontWeight: FontWeight.w700,
            fontSize: 12.5,
          ),
        ),
      ),
      if (onRemove != null) _removeButton(removeTip ?? 'Remove', onRemove),
    ],
  );

  List<Widget> _kittySection() => [
    for (var i = 0; i < _kitty.length; i++) ...[
      if (_kitty.length > 1)
        _rowHeader(
          'Kitty ${i + 1}',
          removeTip: 'Remove this kitty',
          onRemove: () => setState(() => _kitty.removeAt(i).dispose()),
        ),
      AppTextField(
        key: ValueKey('conversion-kitty-group-$i'),
        controller: _kitty[i].group,
        label: 'Kitty group no *',
        icon: Icons.groups_outlined,
        onChanged: (_) => _changed(),
      ),
      const SizedBox(height: AppSpacing.md),
      AppTextField(
        key: ValueKey('conversion-kitty-account-$i'),
        controller: _kitty[i].account,
        label: 'Kitty account no *',
        icon: Icons.account_balance_wallet_outlined,
        onChanged: (_) => _changed(),
      ),
      const SizedBox(height: AppSpacing.md),
      AppTextField(
        key: ValueKey('conversion-kitty-amount-$i'),
        controller: _kitty[i].amount,
        label: 'Kitty amount (₹) *',
        icon: Icons.currency_rupee_rounded,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        inputFormatters: _amountFormat,
        onChanged: (_) => _changed(),
      ),
      const SizedBox(height: AppSpacing.md),
    ],
    if (_kitty.length < _maxRows)
      Align(
        alignment: Alignment.centerLeft,
        child: AppButton(
          key: const ValueKey('conversion-add-kitty'),
          label: 'Add another kitty',
          icon: Icons.add,
          variant: AppButtonVariant.tertiary,
          keepLabelOnMobile: true,
          onPressed: () => setState(() => _kitty.add(_KittyRow())),
        ),
      ),
    if (_kitty.length > 1)
      _totalLine('Total kitty amount', _sum(_kitty.map((r) => r.amount))),
    const SizedBox(height: AppSpacing.md),
    _dateButton(
      key: const ValueKey('conversion-kitty-date'),
      label: 'Kitty enrolment date *',
      value: _kittyDate,
      onPressed: () => _pickDate(bill: false),
    ),
  ];

  List<Widget> _purchaseSection() => [
    for (var i = 0; i < _invoices.length; i++) ...[
      if (_invoices.length > 1)
        _rowHeader(
          'Invoice ${i + 1}',
          removeTip: 'Remove this invoice',
          onRemove: () => setState(() => _invoices.removeAt(i).dispose()),
        ),
      AppTextField(
        key: ValueKey('conversion-invoice-number-$i'),
        controller: _invoices[i].number,
        label: 'Invoice number *',
        icon: Icons.receipt_long_outlined,
        onChanged: (_) => _changed(),
      ),
      const SizedBox(height: AppSpacing.md),
      AppTextField(
        key: ValueKey('conversion-invoice-amount-$i'),
        controller: _invoices[i].amount,
        label: 'Purchase amount (₹) *',
        icon: Icons.currency_rupee_rounded,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        inputFormatters: _amountFormat,
        onChanged: (_) => _changed(),
      ),
      const SizedBox(height: AppSpacing.md),
    ],
    if (_invoices.length < _maxRows)
      Align(
        alignment: Alignment.centerLeft,
        child: AppButton(
          key: const ValueKey('conversion-add-invoice'),
          label: 'Add another invoice',
          icon: Icons.add,
          variant: AppButtonVariant.tertiary,
          keepLabelOnMobile: true,
          onPressed: () => setState(() => _invoices.add(_InvoiceRow())),
        ),
      ),
    if (_invoices.length > 1)
      _totalLine('Total purchase amount', _sum(_invoices.map((r) => r.amount))),
    const SizedBox(height: AppSpacing.md),
    _dateButton(
      key: const ValueKey('conversion-bill-date'),
      label: 'Bill date *',
      value: _billDate,
      onPressed: () => _pickDate(bill: true),
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final missing = _missing;
    final noShowrooms = widget.showrooms.isEmpty;
    return AppSideSheetScaffold(
      title: widget.alreadyRecorded > 0
          ? 'Record another purchase'
          : 'Conversion details',
      onClose: () => Navigator.of(context).pop(false),
      bottomNavigationBar: Padding(
        padding: const EdgeInsets.all(AppSpacing.lg),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (missing.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                child: Text(
                  'Still needed: ${missing.join(', ')}',
                  key: const ValueKey('conversion-missing'),
                  style: TextStyle(color: colors.textSecondary, fontSize: 12.5),
                ),
              ),
            AppButton(
              key: const ValueKey('conversion-save'),
              label: _working ? 'Saving...' : 'Save conversion details',
              icon: Icons.check_rounded,
              fullWidth: true,
              keepLabelOnMobile: true,
              loading: _working,
              onPressed: missing.isNotEmpty || _working ? null : _save,
            ),
          ],
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.all(AppSpacing.lg),
        children: [
          FormSection(
            title: widget.customerName,
            icon: Icons.verified_outlined,
            subtitle:
                'What this customer bought or enrolled in. Fields marked * are needed.',
            embedded: true,
            children: [
              AppSearchableSelect<String>(
                key: const ValueKey('conversion-type'),
                value: _type,
                label: 'Conversion type *',
                icon: Icons.category_outlined,
                items: [
                  for (final t in kConversionTypes)
                    AppSearchableItem(t.key, t.label),
                ],
                onChanged: (v) => setState(() => _type = v ?? _type),
              ),
              if (widget.purchaseClosedFrom != null) ...[
                const SizedBox(height: AppSpacing.sm),
                Text(
                  'Purchase bills dated ${formatDate(widget.purchaseClosedFrom)} or later come '
                  'from the showroom billing by themselves — you do not type them in. '
                  'Add a Kitty enrolment here.',
                  key: const ValueKey('conversion-purchase-closed'),
                  style: TextStyle(color: colors.textSecondary, fontSize: 12.5),
                ),
              ],
              const SizedBox(height: AppSpacing.md),
              AppTextField(
                key: const ValueKey('conversion-customer-id'),
                controller: _customerId,
                label: 'Customer ID *',
                icon: Icons.badge_outlined,
                onChanged: (_) => _changed(),
              ),
              const SizedBox(height: AppSpacing.md),
              AppTextField(
                key: const ValueKey('conversion-mobile'),
                controller: _mobile,
                label: 'Mobile no. of the Customer ID *',
                icon: Icons.phone_android_outlined,
                helper: 'The 10-digit number the Customer ID was made with.',
                helperBelowField: true,
                keyboardType: TextInputType.phone,
                inputFormatters: [
                  FilteringTextInputFormatter.digitsOnly,
                  LengthLimitingTextInputFormatter(10),
                ],
                onChanged: (_) => _changed(),
              ),
              const SizedBox(height: AppSpacing.md),
              if (noShowrooms)
                Text(
                  'No showroom is set up yet. Ask an admin to add a branch first.',
                  key: const ValueKey('conversion-no-showrooms'),
                  style: TextStyle(color: colors.textSecondary),
                )
              else
                AppSearchableSelect<String>(
                  key: const ValueKey('conversion-showroom'),
                  value: _showroomId ?? '',
                  label: 'Showroom code *',
                  icon: Icons.storefront_outlined,
                  items: [
                    if (_showroomId == null)
                      const AppSearchableItem('', 'Choose a showroom'),
                    for (final s in widget.showrooms)
                      AppSearchableItem(s.id, s.label),
                  ],
                  onChanged: (v) => setState(
                    () => _showroomId = (v == null || v.isEmpty) ? null : v,
                  ),
                ),
            ],
          ),
          if (_hasKitty) ...[
            const SizedBox(height: AppSpacing.lg),
            FormSection(
              title: 'Kitty',
              icon: Icons.savings_outlined,
              embedded: true,
              children: _kittySection(),
            ),
          ],
          if (_hasPurchase) ...[
            const SizedBox(height: AppSpacing.lg),
            FormSection(
              title: 'Purchase',
              icon: Icons.shopping_bag_outlined,
              embedded: true,
              children: _purchaseSection(),
            ),
          ],
          const SizedBox(height: AppSpacing.lg),
          FormSection(
            title: 'Bill link',
            icon: Icons.link_outlined,
            embedded: true,
            children: [
              AppTextField(
                key: const ValueKey('conversion-bill-url'),
                controller: _billUrl,
                label: 'Bill URL (optional)',
                icon: Icons.link_outlined,
                hint: 'https://…',
                keyboardType: TextInputType.url,
                onChanged: (_) => _changed(),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
