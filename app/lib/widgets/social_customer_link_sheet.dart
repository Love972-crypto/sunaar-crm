import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:provider/provider.dart';

import '../core/hrms_clay.dart';
import '../core/theme.dart';
import '../models/customer.dart';
import '../services/customer_api.dart';
import '../services/social_inbox_api.dart';
import 'app_button.dart';
import 'app_chip.dart';
import 'app_error_state.dart';
import 'app_side_sheet.dart';
import 'app_text_field.dart';
import 'brand_loading_view.dart';
import 'empty_state.dart';

/// Scope-safe operator flow for attaching an unlinked provider identity to an
/// existing CRM lead. It intentionally has no create or relink affordance.
class SocialCustomerLinkSheet extends StatefulWidget {
  const SocialCustomerLinkSheet({
    super.key,
    required this.thread,
    this.customerApi,
    this.socialApi,
  });

  final SocialThread thread;
  final CustomerApi? customerApi;
  final SocialInboxApi? socialApi;

  @override
  State<SocialCustomerLinkSheet> createState() =>
      _SocialCustomerLinkSheetState();
}

class _SocialCustomerLinkSheetState extends State<SocialCustomerLinkSheet> {
  final _search = TextEditingController();
  Timer? _searchDebounce;
  List<Customer> _customers = const [];
  Customer? _selected;
  int _page = 1;
  int _total = 0;
  int _generation = 0;
  bool _loading = true;
  bool _searching = false;
  bool _loadingMore = false;
  bool _linking = false;
  bool _uncertain = false;
  bool _linkBlocked = false;
  String? _loadError;
  String? _notice;
  _NoticeTone _noticeTone = _NoticeTone.warning;

  CustomerApi get _customerApi =>
      widget.customerApi ?? context.read<CustomerApi>();
  SocialInboxApi get _socialApi =>
      widget.socialApi ?? context.read<SocialInboxApi>();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || widget.thread.customerId != null) return;
      final generation = ++_generation;
      _loadCustomers(generation: generation);
    });
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _search.dispose();
    super.dispose();
  }

  void _onSearchChanged(String _) {
    _searchDebounce?.cancel();
    final generation = ++_generation;
    setState(() {
      _searching = true;
      _loadError = null;
    });
    _searchDebounce = Timer(
      const Duration(milliseconds: 350),
      () => _loadCustomers(generation: generation),
    );
  }

  Future<void> _refreshCustomers() async {
    final generation = ++_generation;
    await _loadCustomers(generation: generation);
  }

  Future<void> _loadCustomers({
    required int generation,
    bool append = false,
  }) async {
    if (append && (_loadingMore || _customers.length >= _total)) return;
    final targetPage = append ? _page + 1 : 1;
    if (mounted) {
      setState(() {
        if (append) {
          _loadingMore = true;
        } else if (_customers.isEmpty) {
          _loading = true;
        } else {
          _searching = true;
        }
        if (!append) _loadError = null;
      });
    }
    try {
      final result = await _customerApi.list(
        search: _search.text.trim(),
        page: targetPage,
        limit: 25,
      );
      if (!mounted || generation != _generation) return;
      setState(() {
        _customers = append
            ? <Customer>[..._customers, ...result.items]
            : result.items;
        _page = result.page;
        _total = result.total;
        _loading = false;
        _searching = false;
        _loadingMore = false;
        _loadError = null;
      });
    } catch (error) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _loading = false;
        _searching = false;
        _loadingMore = false;
        _loadError = _customerLoadMessage(error);
      });
    }
  }

  String _customerLoadMessage(Object error) {
    if (error is DioException) {
      return switch (error.response?.statusCode) {
        401 => 'Your session expired. Sign in again, then retry.',
        403 =>
          'You do not have permission to view CRM leads in this conversation scope.',
        _ => 'Visible CRM leads could not be loaded.',
      };
    }
    return 'Visible CRM leads could not be loaded.';
  }

  void _select(Customer customer) {
    if (_linking || _uncertain || _linkBlocked) return;
    setState(() {
      _selected = customer;
      _notice = null;
    });
  }

  bool _isTransportAmbiguous(DioException error) => error.response == null;

  Future<void> _linkSelected() async {
    final selected = _selected;
    if (selected == null || _linking || _linkBlocked) return;
    if (_uncertain) {
      await _reconcileSelected();
      return;
    }
    setState(() {
      _linking = true;
      _notice = null;
    });
    try {
      final result = await _socialApi.linkCustomer(
        widget.thread.id,
        customerId: selected.id,
      );
      if (!mounted) return;
      Navigator.of(context).pop(result);
    } on DioException catch (error) {
      if (!mounted) return;
      if (_isTransportAmbiguous(error)) {
        setState(() {
          _uncertain = true;
          _noticeTone = _NoticeTone.warning;
          _notice =
              'The connection ended before the link was confirmed. Checking the refreshed inbox now.';
        });
        await _reconcileSelected();
        return;
      }
      _handleDefiniteLinkError(error);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _linking = false;
        _uncertain = true;
        _noticeTone = _NoticeTone.warning;
        _notice =
            'The link outcome could not be confirmed. Check status before taking another action.';
      });
    }
  }

  void _handleDefiniteLinkError(DioException error) {
    final data = error.response?.data;
    final code = data is Map ? data['error']?.toString() : null;
    final status = error.response?.statusCode;
    final conflict = const {
      'social_identity_already_linked',
      'social_thread_already_linked',
      'social_identity_thread_conflict',
      'social_identity_source_conflict',
    }.contains(code);
    var reloadCustomers = false;
    setState(() {
      _linking = false;
      _uncertain = false;
      _noticeTone = _NoticeTone.error;
      if (conflict) {
        _linkBlocked = true;
        _notice =
            'This social identity is already linked to another CRM lead. Relinking is disabled to protect conversation history.';
      } else if (status == 401 || status == 403) {
        _linkBlocked = true;
        _notice =
            'You no longer have permission to link this conversation. Ask an admin to review your CRM access.';
      } else if (code == 'customer_not_found') {
        _selected = null;
        _notice =
            'That CRM lead is no longer visible in your scope. Search and select another visible lead.';
        reloadCustomers = true;
      } else if (code == 'social_inbox_not_migrated') {
        _linkBlocked = true;
        _notice =
            'Social Inbox setup is incomplete. Ask an admin to finish the server migration.';
      } else {
        _notice =
            'The CRM lead could not be linked. Review the selection and retry.';
      }
    });
    if (reloadCustomers) {
      final generation = ++_generation;
      unawaited(_loadCustomers(generation: generation));
    }
  }

  Future<void> _reconcileSelected() async {
    final selected = _selected;
    if (selected == null || _linkBlocked) return;
    setState(() {
      _linking = true;
      _noticeTone = _NoticeTone.warning;
      _notice = 'Checking the current CRM link status.';
    });
    try {
      final refreshed = await _findRefreshedThread(selected);
      if (!mounted) return;
      if (refreshed?.customerId == selected.id) {
        Navigator.of(context).pop(
          SocialCustomerLinkResult(
            threadId: widget.thread.id,
            customerId: selected.id,
            customerName: refreshed?.customerName ?? selected.name,
            linkedThreads: 1,
          ),
        );
        return;
      }
      if (refreshed?.customerId != null) {
        setState(() {
          _linking = false;
          _uncertain = false;
          _linkBlocked = true;
          _noticeTone = _NoticeTone.error;
          _notice =
              'This social identity is already linked to another CRM lead. Relinking is disabled to protect conversation history.';
        });
        return;
      }
      if (refreshed != null) {
        setState(() {
          _linking = false;
          _uncertain = false;
          _noticeTone = _NoticeTone.warning;
          _notice =
              'The refreshed inbox shows that no CRM link was saved. You can safely try again.';
        });
        return;
      }
      setState(() {
        _linking = false;
        _uncertain = true;
        _noticeTone = _NoticeTone.warning;
        _notice =
            'The refreshed inbox still cannot confirm the outcome. Close this sheet and refresh before taking another action.';
      });
    } on DioException catch (error) {
      if (!mounted) return;
      final forbidden =
          error.response?.statusCode == 401 ||
          error.response?.statusCode == 403;
      setState(() {
        _linking = false;
        _uncertain = !forbidden;
        _linkBlocked = forbidden;
        _noticeTone = forbidden ? _NoticeTone.error : _NoticeTone.warning;
        _notice = forbidden
            ? 'You no longer have permission to check this conversation link.'
            : 'The current link status could not be checked. Close this sheet and refresh before taking another action.';
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _linking = false;
        _uncertain = true;
        _noticeTone = _NoticeTone.warning;
        _notice =
            'The current link status could not be checked. Close this sheet and refresh before taking another action.';
      });
    }
  }

  Future<SocialThread?> _findRefreshedThread(Customer selected) async {
    final searchTerms = <String>{
      selected.name.trim(),
      if (widget.thread.displayName?.trim().isNotEmpty == true)
        widget.thread.displayName!.trim(),
      if (widget.thread.username?.trim().isNotEmpty == true)
        widget.thread.username!.trim(),
      if (widget.thread.lastMessagePreview?.trim().isNotEmpty == true)
        widget.thread.lastMessagePreview!.trim(),
    }..removeWhere((value) => value.isEmpty);
    Object? lastError;
    for (final term in searchTerms) {
      try {
        final thread = await _socialApi.findThreadById(
          widget.thread.id,
          platform: widget.thread.platform,
          query: term,
        );
        if (thread != null) return thread;
      } catch (error) {
        lastError = error;
      }
    }
    if (lastError != null) throw lastError;
    return null;
  }

  @override
  Widget build(BuildContext context) {
    if (widget.thread.customerId != null) {
      return AppSideSheetScaffold(
        title: 'CRM lead',
        onClose: () => Navigator.of(context).pop(),
        body: EmptyState(
          icon: Icons.person_rounded,
          title: 'Already linked',
          message: widget.thread.linkedLeadLabel,
        ),
      );
    }
    return AppSideSheetScaffold(
      resizeToAvoidBottomInset: false,
      title: 'Link CRM lead',
      onClose: () => Navigator.of(context).pop(),
      body: ListView(
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: const EdgeInsets.all(AppSpacing.md),
        children: [
          _SocialIdentitySummary(thread: widget.thread),
          const SizedBox(height: AppSpacing.lg),
          AppTextField(
            controller: _search,
            label: 'Search CRM leads',
            hint: 'Name, phone, email, or city',
            icon: Icons.person_search_rounded,
            textInputAction: TextInputAction.search,
            onChanged: _onSearchChanged,
            onSubmitted: (_) => _refreshCustomers(),
          ),
          if (_notice != null) ...[
            const SizedBox(height: AppSpacing.md),
            _LinkNotice(message: _notice!, tone: _noticeTone),
          ],
          const SizedBox(height: AppSpacing.lg),
          Row(
            children: [
              Expanded(
                child: Text(
                  'Visible CRM leads',
                  style: TextStyle(
                    color: context.colors.textPrimary,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              if (_searching)
                const SizedBox(
                  width: 24,
                  height: 24,
                  child: BrandLoadingView(size: 22),
                )
              else if (!_loading && _loadError == null)
                AppChip(
                  label: '$_total found',
                  variant: AppChipVariant.neutral,
                  icon: Icons.people_outline_rounded,
                ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          ..._resultWidgets(),
        ],
      ),
      bottomNavigationBar: HrmsClayControlBar(
        safeBottom: true,
        padding: EdgeInsets.fromLTRB(
          AppSpacing.md,
          AppSpacing.sm,
          AppSpacing.md,
          _keyboardInset + (_keyboardInset > 0 ? AppSpacing.sm : AppSpacing.md),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_selected != null) ...[
              Text(
                'Selected: ${_selected!.name}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: context.colors.textSecondary,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
            ],
            AppButton(
              label: _linkBlocked
                  ? 'Link unavailable'
                  : _uncertain
                  ? 'Check status'
                  : 'Link CRM lead',
              icon: _uncertain
                  ? Icons.sync_rounded
                  : Icons.person_add_alt_1_rounded,
              fullWidth: true,
              keepLabelOnMobile: true,
              loading: _linking,
              onPressed: _selected == null || _linking || _linkBlocked
                  ? null
                  : _linkSelected,
            ),
          ],
        ),
      ),
    );
  }

  double get _keyboardInset {
    final mediaInset = MediaQuery.viewInsetsOf(context).bottom;
    final view = View.of(context);
    final rawViewInset = view.viewInsets.bottom / view.devicePixelRatio;
    return mediaInset > rawViewInset ? mediaInset : rawViewInset;
  }

  List<Widget> _resultWidgets() {
    if (_loading && _customers.isEmpty) {
      return const [
        SizedBox(
          height: 240,
          child: BrandLoadingView(message: 'Loading CRM leads...'),
        ),
      ];
    }
    if (_loadError != null && _customers.isEmpty) {
      return [
        AppErrorState(
          title: 'CRM leads unavailable',
          message: _loadError!,
          onRetry: _refreshCustomers,
          scrollable: false,
          padding: const EdgeInsets.symmetric(vertical: AppSpacing.xl),
        ),
      ];
    }
    if (_customers.isEmpty) {
      return [
        EmptyState(
          embedded: true,
          title: _search.text.trim().isEmpty
              ? 'No visible CRM leads'
              : 'No matching CRM leads',
          message: _search.text.trim().isEmpty
              ? 'No existing lead is available in your CRM scope.'
              : 'Try another name, phone, email, or city.',
        ),
      ];
    }
    return [
      if (_loadError != null) ...[
        _LinkNotice(message: _loadError!, tone: _NoticeTone.error),
        const SizedBox(height: AppSpacing.md),
      ],
      for (final customer in _customers) ...[
        _SocialCustomerResultCard(
          customer: customer,
          selected: customer.id == _selected?.id,
          enabled: !_linking && !_uncertain && !_linkBlocked,
          onTap: () => _select(customer),
        ),
        const SizedBox(height: AppSpacing.md),
      ],
      if (_customers.length < _total)
        AppButton(
          label: 'Load more leads',
          icon: Icons.expand_more_rounded,
          variant: AppButtonVariant.secondary,
          fullWidth: true,
          loading: _loadingMore,
          onPressed: _loadingMore
              ? null
              : () => _loadCustomers(generation: _generation, append: true),
        ),
    ];
  }
}

enum _NoticeTone { warning, error }

class _LinkNotice extends StatelessWidget {
  const _LinkNotice({required this.message, required this.tone});

  final String message;
  final _NoticeTone tone;

  @override
  Widget build(BuildContext context) {
    final accent = tone == _NoticeTone.error
        ? AppColors.error
        : AppColors.warning;
    return HrmsClaySurface(
      accent: accent,
      compact: true,
      padding: const EdgeInsets.all(AppSpacing.md),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            tone == _NoticeTone.error
                ? Icons.error_outline_rounded
                : Icons.info_outline_rounded,
            color: context.hrmsClay.semanticInk(
              accent,
              background: context.hrmsClay.semanticSurface(accent),
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              message,
              style: TextStyle(
                color: context.colors.textPrimary,
                fontWeight: FontWeight.w600,
                height: 1.35,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SocialIdentitySummary extends StatelessWidget {
  const _SocialIdentitySummary({required this.thread});

  final SocialThread thread;

  @override
  Widget build(BuildContext context) {
    final instagram = thread.platform == 'instagram';
    return HrmsClaySurface(
      tone: HrmsClayTone.lilac,
      compact: true,
      padding: const EdgeInsets.all(AppSpacing.md),
      child: Row(
        children: [
          IconTheme(
            data: IconThemeData(color: context.colors.textPrimary, size: 22),
            child: instagram
                ? const FaIcon(FontAwesomeIcons.instagram)
                : const Icon(Icons.facebook_rounded),
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Text(
              thread.identityLabel,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: context.colors.textPrimary,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          const AppChip(
            label: 'Not linked',
            variant: AppChipVariant.warning,
            icon: Icons.link_off_rounded,
          ),
        ],
      ),
    );
  }
}

class _SocialCustomerResultCard extends StatelessWidget {
  const _SocialCustomerResultCard({
    required this.customer,
    required this.selected,
    required this.enabled,
    required this.onTap,
  });

  final Customer customer;
  final bool selected;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      enabled: enabled,
      label: '${selected ? 'Selected' : 'Select'} CRM lead ${customer.name}',
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        child: InkWell(
          onTap: enabled ? onTap : null,
          borderRadius: BorderRadius.circular(AppRadius.lg),
          child: HrmsClaySurface(
            accent: selected ? AppColors.primary : null,
            compact: true,
            padding: const EdgeInsets.all(AppSpacing.md),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  selected
                      ? Icons.radio_button_checked_rounded
                      : Icons.radio_button_off_rounded,
                  color: selected
                      ? AppColors.primary
                      : context.colors.textSecondary,
                ),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        customer.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: context.colors.textPrimary,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      if (customer.phone?.trim().isNotEmpty == true) ...[
                        const SizedBox(height: AppSpacing.xs),
                        _CustomerFact(
                          icon: Icons.phone_outlined,
                          value: customer.phone!.trim(),
                        ),
                      ],
                      if (customer.email?.trim().isNotEmpty == true) ...[
                        const SizedBox(height: AppSpacing.xs),
                        _CustomerFact(
                          icon: Icons.email_outlined,
                          value: customer.email!.trim(),
                        ),
                      ],
                      if (customer.city?.trim().isNotEmpty == true) ...[
                        const SizedBox(height: AppSpacing.xs),
                        _CustomerFact(
                          icon: Icons.location_city_outlined,
                          value: customer.city!.trim(),
                        ),
                      ],
                      const SizedBox(height: AppSpacing.sm),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: AppChip(
                          label: _stageLabel(customer.lifecycleStage),
                          variant: AppChipVariant.neutral,
                          icon: Icons.flag_outlined,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _CustomerFact extends StatelessWidget {
  const _CustomerFact({required this.icon, required this.value});

  final IconData icon;
  final String value;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Icon(icon, size: 14, color: context.colors.textSecondary),
      const SizedBox(width: AppSpacing.xs),
      Expanded(
        child: Text(
          value,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: context.colors.textSecondary,
            fontSize: 12,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    ],
  );
}

String _stageLabel(String value) => switch (value) {
  'lead' => 'Lead',
  'opportunity' => 'Opportunity',
  'customer' => 'Customer',
  'won' => 'Won',
  'lost' => 'Lost',
  _ => 'CRM lead',
};
