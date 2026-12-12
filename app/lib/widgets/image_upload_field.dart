import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/snackbars.dart';
import '../core/theme.dart';
import '../services/upload_api.dart';
import 'app_button.dart';

/// A self-contained image upload control: shows the current image (or a placeholder),
/// and Change / Remove actions. On "Change" it picks an image, uploads it to R2 (presigned
/// PUT), then calls [onChanged] with the new public URL so the parent can PERSIST it
/// (settings / profile PATCH). "Remove" calls [onChanged] with null. The whole pick →
/// upload → persist runs under one busy state; errors surface as a snackbar.
class ImageUploadField extends StatefulWidget {
  const ImageUploadField({
    super.key,
    required this.imageUrl,
    required this.purpose, // 'logo' | 'avatar'
    required this.onChanged, // Future<void> Function(String? url)
    this.circle = false,
    this.size = 96,
    this.placeholderIcon,
    this.enabled = true,
  });

  final String? imageUrl;
  final String purpose;
  final Future<void> Function(String? url) onChanged;
  final bool circle;
  final double size;
  final IconData? placeholderIcon;
  final bool enabled;

  @override
  State<ImageUploadField> createState() => _ImageUploadFieldState();
}

class _ImageUploadFieldState extends State<ImageUploadField> {
  bool _busy = false;

  Future<void> _pickAndUpload() async {
    if (_busy) return;
    final api = context.read<UploadApi>();
    setState(() => _busy = true);
    try {
      final picked = await pickImage();
      if (picked == null) return; // user cancelled — no error
      final url = await api.uploadImage(purpose: widget.purpose, image: picked);
      await widget.onChanged(url);
    } on ImagePickError catch (e) {
      if (mounted) AppSnack.warning(context, e.message);
    } on DioException catch (e) {
      if (mounted) AppSnack.error(context, _dioMsg(e));
    } catch (_) {
      if (mounted)
        AppSnack.error(
          context,
          'Could not upload the image. Please try again.',
        );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _remove() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await widget.onChanged(null);
    } catch (_) {
      if (mounted)
        AppSnack.error(
          context,
          'Could not remove the image. Please try again.',
        );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _dioMsg(DioException e) {
    final code = e.response?.data is Map
        ? (e.response!.data as Map)['error']?.toString()
        : null;
    switch (code) {
      case 'storage_unconfigured':
        return 'Image storage isn\'t set up yet. Add the R2 public bucket in the backend.';
      case 'forbidden':
        return 'You don\'t have permission to change this image.';
      case 'invalid_body':
        return 'That image could not be saved.';
    }
    if (e.type == DioExceptionType.connectionError) {
      return 'Could not reach the server. Is the backend running?';
    }
    return 'Could not upload the image. Please try again.';
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final hasImage = widget.imageUrl != null && widget.imageUrl!.isNotEmpty;
    final radius = BorderRadius.circular(
      widget.circle ? widget.size : AppRadius.md,
    );
    final icon =
        widget.placeholderIcon ??
        (widget.circle ? Icons.person_outline : Icons.image_outlined);

    final preview = Container(
      width: widget.size,
      height: widget.size,
      decoration: BoxDecoration(
        color: colors.surfaceMuted,
        borderRadius: radius,
        border: Border.all(color: colors.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (hasImage)
            Image.network(
              widget.imageUrl!,
              fit: BoxFit.cover,
              gaplessPlayback: true,
              loadingBuilder: (ctx, child, progress) => progress == null
                  ? child
                  : const Center(child: _MiniSpinner()),
              errorBuilder: (_, _, _) => Center(
                child: Icon(
                  Icons.broken_image_outlined,
                  size: widget.size * 0.34,
                  color: colors.textSecondary,
                ),
              ),
            )
          else
            Center(
              child: Icon(
                icon,
                size: widget.size * 0.4,
                color: colors.fieldIconIdle,
              ),
            ),
          if (_busy)
            Container(
              color: Colors.black.withValues(alpha: 0.35),
              child: const Center(child: _MiniSpinner(light: true)),
            ),
        ],
      ),
    );

    final actions = Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AppButton(
          label: hasImage ? 'Change' : 'Upload',
          icon: Icons.upload_outlined,
          variant: AppButtonVariant.secondary,
          keepLabelOnMobile: true,
          onPressed: widget.enabled && !_busy ? _pickAndUpload : null,
        ),
        if (hasImage) ...[
          const SizedBox(height: AppSpacing.sm),
          AppButton(
            label: 'Remove',
            icon: Icons.delete_outline,
            variant: AppButtonVariant.tertiary,
            keepLabelOnMobile: true,
            onPressed: widget.enabled && !_busy ? _remove : null,
          ),
        ],
        const SizedBox(height: AppSpacing.xs),
        Text(
          'PNG, JPG or WEBP · up to 5 MB',
          style: TextStyle(color: colors.textSecondary, fontSize: 11.5),
        ),
      ],
    );

    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        preview,
        const SizedBox(width: AppSpacing.lg),
        Expanded(child: actions),
      ],
    );
  }
}

class _MiniSpinner extends StatelessWidget {
  const _MiniSpinner({this.light = false});
  final bool light;
  @override
  Widget build(BuildContext context) => SizedBox(
    width: 22,
    height: 22,
    child: CircularProgressIndicator(
      strokeWidth: 2.4,
      color: light ? Colors.white : AppColors.primary,
    ),
  );
}
