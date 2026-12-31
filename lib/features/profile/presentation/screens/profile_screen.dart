import '../../../../core/theme/app_tokens.dart';
import '../../../../core/design/phone_field.dart';
import '../../../../core/design/pro_crown.dart';
import '../../../../core/utils/countries.dart';
import '../../../business/presentation/business_identity.dart';
import '../widgets/change_password_dialog.dart';
import '../widgets/up_to_date_dialog.dart';
import '../widgets/business_stock_alerts.dart';
import '../widgets/settings_cards.dart';
import '../../../business/presentation/active_business_scope.dart';
import 'dart:io';
import 'dart:math' as math;
import 'package:url_launcher/url_launcher.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../../../../core/design/app_time_picker.dart';
import 'package:image_picker/image_picker.dart';
import '../../../../core/services/supabase_service.dart';
import '../../../../core/utils/image_helper.dart';
import '../../../auth/data/auth_repository.dart';
import '../../../auth/presentation/widgets/verify_email_notice.dart';
import '../../../auth/models/app_user.dart';
import '../../../business/data/business_repository.dart';
import '../../../dashboard/data/first_sale.dart';
import '../../../business/models/business.dart';
import '../../../business/presentation/screens/business_info_screen.dart';
import '../../../business/presentation/screens/modules_screen.dart';
import '../../../home/presentation/widgets/where_things_moved_sheet.dart';
import '../../../feedback/presentation/feedback_screen.dart';
import '../../../team/presentation/screens/activity_screen.dart';
import '../../../team/presentation/screens/employees_screen.dart';
import '../../../business/presentation/widgets/business_selector_modal.dart';
import '../../../legal/presentation/screens/legal_document_screen.dart';
import '../../../team/data/team_repository.dart';
import '../../../../core/theme/theme_controller.dart';
import '../../../../core/services/update_service.dart';
import '../../../../core/widgets/update_dialog.dart';
import '../../../../core/design/app_dialog.dart';
import '../../../../core/design/danger_button.dart';
import '../../../../core/design/status_pill.dart';
import '../../../../core/widgets/image_source_picker_modal.dart';
import '../../../backup/data/auto_backup_service.dart';
import '../../../pro/data/pro_service.dart';
import '../../../pro/presentation/screens/pro_screen.dart';
import '../../../../core/services/phone_alerts_service.dart';
import '../../../backup/data/backup_service.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../../core/services/sync_queue.dart';
import '../../../../core/permissions/permissions.dart';
import '../../data/personal_data_export.dart';
import 'package:flutter/services.dart';
import '../../../../core/security/app_lock.dart';
import '../../../home/presentation/widgets/whats_new_sheet.dart';
import '../../../home/navigation/app_pane.dart';

class ProfileScreen extends StatefulWidget {
  final VoidCallback onLogout;

  const ProfileScreen({super.key, required this.onLogout});

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> with ActiveBusinessAware {
  @override
  void onActiveBusinessChanged() => _onBusinessChanged();

  final _authRepo = AuthRepository.instance;
  final _businessRepo = BusinessRepository.instance;
  final _supabase = SupabaseService.instance;

  late TextEditingController _nameController;
  late TextEditingController _phoneController;

  AppUser? _user;

  // Bloqueo con PIN o huella (0.16.0, fase 6)
  bool _lockOn = false;
  bool _bioOn = false;
  bool _bioAvailable = false;
  int _lockAfter = AppLock.defaultAfter;
  Business? _activeBusiness;
  String _currentBusinessRole = 'OWNER';
  String? _avatarPath;
  bool _isLoading = false;
  bool _isEditingProfile = false;
  bool _isCloudSyncEnabled = false;
  bool _isManualSyncing = false;
  bool _isCheckingUpdate = false;
  String _currentAppVersion = '1.0.0';

  // Copias automáticas en el celular
  bool _autoBackupEnabled = true;
  bool _isBackingUp = false;
  List<AutoBackup> _autoBackups = const [];

  // Avisos en el celular
  bool _stockAlerts = false;
  bool _summaryAlerts = false;

  /// Recordatorio para cerrar la caja (0.15.0)
  bool _cashAlerts = true;
  bool _firstSaleAlerts = true;
  bool _firstSalePending = false;
  int _cashHour = PhoneAlertsService.defaultCashHour;
  bool _orderAlerts = true;

  /// Android dio permiso para mostrar avisos
  bool _alertsAllowed = true;
  int _summaryHour = PhoneAlertsService.defaultSummaryHour;

  @override
  void initState() {
    super.initState();
    _loadLock();
    _user = _authRepo.currentUser;
    _nameController = TextEditingController(text: _user?.name ?? '');
    _phoneController = TextEditingController(text: _user?.phone ?? '');
    _avatarPath = _user?.avatarPath;
    _loadActiveBusiness();
    _loadCloudSyncStatus();
    _loadAppVersion();
    _loadAutoBackups();
    _loadAlerts();
  }

  Future<void> _loadAlerts() async {
    final alerts = PhoneAlertsService.instance;
    if (!alerts.isSupported) return;
    try {
      final stock = await alerts.stockAlertsEnabled();
      final summary = await alerts.summaryEnabled();
      final hour = await alerts.summaryHour();
      final orders = await alerts.ordersEnabled();
      final cash = await alerts.cashReminderEnabled();
      final firstSale = await alerts.firstSaleReminderEnabled();
      final biz = BusinessRepository.instance.currentActiveBusiness;
      final firstPending = biz != null && await FirstSale.pending(biz.id);
      final cashHour = await alerts.cashHour();
      final allowed = await alerts.hasPermission();
      if (mounted) {
        setState(() {
          _orderAlerts = orders;
          _cashAlerts = cash;
          _firstSaleAlerts = firstSale;
          _firstSalePending = firstPending;
          _cashHour = cashHour;
          _alertsAllowed = allowed;
          _stockAlerts = stock;
          _summaryAlerts = summary;
          _summaryHour = hour;
        });
      }
    } catch (_) {}
  }

  Future<void> _setAlert(bool stock, bool value) async {
    final alerts = PhoneAlertsService.instance;
    final ok = stock ? await alerts.setStockAlerts(value) : await alerts.setSummary(value);
    if (!mounted) return;
    if (!ok) {
      AppToast.showWarning(
        context,
        'Android no dio permiso para mostrar avisos. Puedes activarlo en Ajustes del celular › Apps › Stockealo › Notificaciones.',
      );
      return;
    }
    setState(() => stock ? _stockAlerts = value : _summaryAlerts = value);
  }

  static String _hourLabel(int hour) {
    final h = hour % 12 == 0 ? 12 : hour % 12;
    return '$h:00 ${hour < 12 ? 'a. m.' : 'p. m.'}';
  }

  Future<void> _pickSummaryHour() async {
    final picked = await showAppTimePicker(
      context,
      initialTime: TimeOfDay(hour: _summaryHour, minute: 0),
      helpText: 'Hora del resumen',
    );
    if (picked == null || !mounted) return;
    await PhoneAlertsService.instance.setSummaryHour(picked.hour);
    setState(() => _summaryHour = picked.hour);
  }

  Future<void> _pickCashHour() async {
    final picked = await showAppTimePicker(
      context,
      initialTime: TimeOfDay(hour: _cashHour, minute: 0),
      helpText: 'Hora de cerrar la caja',
    );
    if (picked == null || !mounted) return;
    await PhoneAlertsService.instance.setCashHour(picked.hour);
    setState(() => _cashHour = picked.hour);
    _refresh.value++;
  }

  void _openAlerts() {
    SettingsSubpage.open(context, title: 'Avisos', refresh: _refresh, children: () {
      final c = context.colors;
      final biz = _businessRepo.currentActiveBusiness;
      return [
        if (biz != null)
          BusinessStockAlerts(
            key: ValueKey('avisos-${biz.id}'),
            businessId: biz.id,
            onChanged: (_) {
              PhoneAlertsService.instance.refreshVisitReminders();
              if (mounted) setState(() {});
              _refresh.value++;
            },
          ),
        // En la web no hay avisos al celular (0.16.8, #53, E1 a): dónde llegan
        if (!PhoneAlertsService.instance.isSupported)
          SettingsGroup(label: 'En tu celular', children: [
            SettingsRow(
              icon: Icons.install_mobile_outlined,
              title: 'Avisos en el celular',
              subtitle: 'Pedidos, stock bajo y resumen del día llegan en la app del celular. Toca para instalarla.',
              onTap: () => launchUrl(Uri.parse('https://stockealo.online/instalar'), mode: LaunchMode.externalApplication),
            ),
          ]),
        if (PhoneAlertsService.instance.isSupported) ...[
        SettingsGroup(label: 'En este celular', children: [
          // Sin permiso del sistema no sale ningún aviso (0.13.5)
          if (!_alertsAllowed)
            SettingsRow(
              icon: Icons.notifications_off_outlined,
              title: 'Activar avisos del celular',
              subtitle: 'Android todavía no deja que Stockealo te avise. Toca para dar el permiso.',
              onTap: () async {
                final ok = await PhoneAlertsService.instance.ensurePermission();
                if (!mounted) return;
                if (!ok) {
                  AppToast.showWarning(context,
                      'Actívalo en Ajustes del celular › Apps › Stockealo › Notificaciones.');
                }
                await _loadAlerts();
                _refresh.value++;
              },
            ),
          SettingsRow.toggle(
            icon: Icons.storefront_outlined,
            title: 'Pedidos de la tienda',
            subtitle: 'Con sonido, cuando llega un pedido de tu tienda en línea, y si lleva 2 horas sin abrir',
            value: _orderAlerts,
            onChanged: (v) async {
              await PhoneAlertsService.instance.setOrders(v);
              if (mounted) setState(() => _orderAlerts = v);
              _refresh.value++;
            },
          ),
          // Con los avisos del negocio apagados no hay de qué avisar (0.18.37)
          if (biz?.stockAlerts ?? true)
            SettingsRow.toggle(
              icon: Icons.inventory_2_outlined,
              title: 'Stock bajo',
              subtitle: 'Cuando un producto llega a su mínimo o se agota, y el día que pasa tu proveedor',
              value: _stockAlerts,
              onChanged: (v) => _setAlert(true, v),
            ),
          SettingsRow.toggle(
            icon: Icons.summarize_outlined,
            title: 'Resumen del día',
            subtitle: 'Ventas, ganancia y lo que falta reponer',
            value: _summaryAlerts,
            onChanged: (v) => _setAlert(false, v),
          ),
          if (_summaryAlerts)
            SettingsRow(
              icon: Icons.schedule_outlined,
              title: 'Hora del resumen',
              subtitle: _hourLabel(_summaryHour),
              onTap: _pickSummaryHour,
            ),
          SettingsRow.toggle(
            icon: Icons.point_of_sale_outlined,
            title: 'Cerrar la caja',
            subtitle: 'Si la caja sigue abierta a la hora de cierre',
            value: _cashAlerts,
            onChanged: (v) async {
              final ok = await PhoneAlertsService.instance.setCashReminder(v);
              if (!mounted) return;
              if (!ok) {
                AppToast.showWarning(context, 'Android no dio permiso para mostrar avisos.');
                return;
              }
              setState(() => _cashAlerts = v);
              _refresh.value++;
            },
          ),
          if (_cashAlerts)
            SettingsRow(
              icon: Icons.schedule_outlined,
              title: 'Hora de cerrar la caja',
              subtitle: _hourLabel(_cashHour),
              onTap: _pickCashHour,
            ),
          // Mientras no haya primera venta (0.17.0)
          if (_firstSalePending)
            SettingsRow.toggle(
              icon: Icons.point_of_sale_outlined,
              title: 'Primera venta',
              subtitle: 'Un aviso a los 2 días si aún no has vendido',
              value: _firstSaleAlerts,
              onChanged: (v) async {
                final ok = await PhoneAlertsService.instance.setFirstSaleReminder(v);
                if (!mounted) return;
                if (!ok) {
                  AppToast.showWarning(context, 'Android no dio permiso para mostrar avisos.');
                  return;
                }
                setState(() => _firstSaleAlerts = v);
                _refresh.value++;
              },
            ),
        ]),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpace.lg),
          child: Text(
            'Se calculan con lo registrado en este celular. Cada persona del equipo elige sus avisos en su propio celular.',
            style: TextStyle(fontSize: AppText.sizeSmall, height: 1.4, color: c.inkMuted),
          ),
        ),
        ],
      ];
    });
  }

  Future<void> _loadAutoBackups() async {
    final auto = AutoBackupService.instance;
    if (!auto.isSupported) return;
    try {
      final enabled = await auto.isEnabled();
      final copies = await auto.list();
      if (mounted) {
        setState(() {
          _autoBackupEnabled = enabled;
          _autoBackups = copies;
        });
      }
    } catch (_) {}
  }

  Future<void> _toggleAutoBackup(bool value) async {
    await AutoBackupService.instance.setEnabled(value);
    setState(() => _autoBackupEnabled = value);
    if (value) {
      await AutoBackupService.instance.runIfDue();
      await _loadAutoBackups();
    }
  }

  Future<void> _backupNow() async {
    setState(() => _isBackingUp = true);
    try {
      await AutoBackupService.instance.backupNow();
      await _loadAutoBackups();
      if (mounted) AppToast.showSuccess(context, 'Copia guardada en este celular');
    } catch (e) {
      if (mounted) AppToast.showError(context, 'No se pudo hacer la copia: $e');
    } finally {
      if (mounted) setState(() => _isBackingUp = false);
    }
  }

  /// "hoy 8:15 a. m.", "ayer 7:02 p. m." o "28/10 9:30 a. m."
  static String _backupWhen(DateTime date) {
    final now = DateTime.now();
    final day = DateTime(date.year, date.month, date.day);
    final today = DateTime(now.year, now.month, now.day);
    final hour = date.hour % 12 == 0 ? 12 : date.hour % 12;
    final time = '$hour:${date.minute.toString().padLeft(2, '0')} ${date.hour < 12 ? 'a. m.' : 'p. m.'}';
    if (day == today) return 'hoy $time';
    if (day == today.subtract(const Duration(days: 1))) return 'ayer $time';
    return '${date.day}/${date.month} $time';
  }

  String get _autoBackupSummary {
    if (!_autoBackupEnabled) return 'Apagada: no se guardan copias nuevas';
    if (_autoBackups.isEmpty) return 'Una copia al día, sin internet. Guarda la última semana';
    return 'Última copia: ${_backupWhen(_autoBackups.first.date)} · Guarda la última semana';
  }

  Future<void> _pickAutoBackup() async {
    await _loadAutoBackups();
    if (!mounted) return;
    if (_autoBackups.isEmpty) {
      AppToast.showInfo(context, 'Todavía no hay copias. Toca "Hacer una copia ahora".');
      return;
    }
    final chosen = await showModalBottomSheet<AutoBackup>(
      context: context,
      showDragHandle: true,
      builder: (ctx) {
        final c = ctx.colors;
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(AppSpace.xl, 0, AppSpace.xl, AppSpace.sm),
                child: Text('Volver a una copia', style: TextStyle(fontSize: AppText.sizeHeading, fontWeight: FontWeight.w800, color: c.ink)),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(AppSpace.xl, 0, AppSpace.xl, AppSpace.md),
                child: Text(
                  'Elige cómo estaban tus datos. Lo que hayas hecho después de esa copia se pierde.',
                  style: TextStyle(fontSize: AppText.sizeBody, color: c.inkMuted),
                ),
              ),
              for (final copy in _autoBackups)
                ListTile(
                  leading: Icon(Icons.history_outlined, color: c.accent),
                  title: Text(_backupWhen(copy.date), style: TextStyle(fontWeight: FontWeight.w600, color: c.ink)),
                  subtitle: Text('${(copy.bytes / 1024).ceil()} KB', style: TextStyle(color: c.inkMuted)),
                  trailing: Icon(Icons.chevron_right_outlined, color: c.inkFaint),
                  onTap: () => Navigator.pop(ctx, copy),
                ),
              const SizedBox(height: AppSpace.md),
            ],
          ),
        );
      },
    );
    if (chosen == null || !mounted) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        final c = ctx.colors;
        return AppDialog(
title: '¿Volver a esta copia?',
content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Tus datos en este celular quedarán como estaban ${_backupWhen(chosen.date)}.'),
              if (_isCloudSyncEnabled) ...[
                const SizedBox(height: AppSpace.md),
                Container(
                  padding: const EdgeInsets.all(AppSpace.md),
                  decoration: BoxDecoration(
                    color: c.warning.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(AppRadius.control),
                  ),
                  child: Text(
                    'Con la nube activa, lo que ya está en la nube volverá a aparecer al sincronizar.',
                    style: TextStyle(fontSize: AppText.sizeSmall, height: 1.35, color: c.ink),
                  ),
                ),
              ],
            ],
          ),
actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Volver a esta copia')),
          ],
);
      },
    );
    if (confirmed != true || !mounted) return;

    try {
      await AutoBackupService.instance.restore(chosen);
      await _loadAutoBackups();
      if (mounted) AppToast.showSuccess(context, 'Listo: tus datos volvieron a esa copia');
    } catch (e) {
      if (mounted) AppToast.showError(context, e.toString().replaceFirst('Exception: ', ''));
    }
  }

  void _onBusinessChanged() {
    if (mounted) {
      _loadActiveBusiness();
    }
  }

  Future<void> _loadAppVersion() async {
    final ver = await UpdateService.instance.getCurrentVersion();
    if (mounted) {
      setState(() => _currentAppVersion = ver);
    }
  }

  Future<void> _handleCheckForUpdates() async {
    setState(() => _isCheckingUpdate = true);
    final updateInfo = await UpdateService.instance.checkForUpdate();
    if (!mounted) return;
    setState(() => _isCheckingUpdate = false);

    if (updateInfo.hasUpdate) {
      UpdateDialog.show(context, updateInfo);
    } else if (updateInfo.errorMessage != null) {
      AppToast.show(context, message: updateInfo.errorMessage!, type: ToastType.warning);
    } else {
      UpToDateDialog.show(context, updateInfo.currentVersion);
    }
  }

  Future<void> _loadCloudSyncStatus() async {
    final enabled = await _supabase.isCloudSyncEnabled();
    if (mounted) {
      setState(() => _isCloudSyncEnabled = enabled);
    }
  }

  Future<void> _loadActiveBusiness() async {
    final current = ActiveBusinessScope.read(context);
    Business? biz = current;
    if (biz == null && _user != null) {
      biz = await _businessRepo.getActiveBusiness(_user!.id, _user!.email);
    }
    if (biz != null) ProService.instance.refresh(biz.id);
    String role = 'OWNER';
    if (biz != null && _user != null) {
      role = await TeamRepository.instance.getUserRoleInBusiness(
        businessId: biz.id,
        userId: _user!.id,
        userEmail: _user!.email,
      );
    }
    if (mounted) {
      setState(() {
        _activeBusiness = biz;
        _currentBusinessRole = role;
      });
    }
  }

  Future<void> _openBusinessSelector() async {
    if (_user == null) return;
    final changed = await BusinessSelectorModal.show(
      context,
      userId: _user!.id,
      onLogout: widget.onLogout,
    );
    if (changed == true) {
      _loadActiveBusiness();
    }
  }

  @override
  void dispose() {
    _nameController.dispose();
    _phoneController.dispose();
    _refresh.dispose();
    super.dispose();
  }

  Future<void> _toggleCloudSync(bool value) async {
    await _supabase.setCloudSyncEnabled(value);
    if (!mounted) return;
    setState(() => _isCloudSyncEnabled = value);

    if (value) {
      AppToast.show(context, message: 'Sincronización en la nube activada. Respaldando datos...', type: ToastType.success);
      _runManualSync();
    } else {
      AppToast.show(context, message: 'Modo Local Privado activo. Tus datos se guardan únicamente en este equipo.', type: ToastType.info);
    }
  }

  Future<void> _runManualSync() async {
    if (_isManualSyncing) return;
    setState(() => _isManualSyncing = true);

    // 0.18.8: primero sube lo que le falta a la nube (sin pisar lo que ya está) y
    // después baja lo de la nube, así este equipo queda con los cambios de los otros.
    // Antes solo subía, y su copia vieja reemplazaba roles, ventas y datos del negocio.
    final res = await _supabase.syncToCloud();
    final user = _user;
    final down = res.success && user != null ? await _supabase.syncFromCloud(user.id, user.email) : res;

    if (!mounted) return;
    setState(() => _isManualSyncing = false);

    if (res.success && down.success) {
      AppToast.show(context, message: 'Respaldo al día: ${res.productsCount} productos y ${res.salesCount} ventas.', type: ToastType.success);
    } else {
      AppToast.show(context, message: (res.success ? down : res).errorMessage ?? syncFailedMessage, type: ToastType.warning);
    }
  }

  Future<void> _pickAvatar(ImageSource source) async {
    final path = source == ImageSource.camera
        ? await ImageHelper.pickFromCamera()
        : await ImageHelper.pickFromGallery();

    if (path != null) {
      setState(() => _avatarPath = path);
      if (_user != null) {
        await _authRepo.updateProfile(
          userId: _user!.id,
          avatarPath: path,
        );
      }
    }
  }

  ImageProvider? _getAvatarImageProvider(String? path) {
    if (path == null || path.trim().isEmpty) return null;
    final cleanPath = path.trim();
    if (cleanPath.startsWith('http://') || cleanPath.startsWith('https://') || cleanPath.startsWith('blob:')) {
      return NetworkImage(cleanPath);
    }
    if (!kIsWeb) {
      try {
        final file = File(cleanPath);
        if (file.existsSync()) {
          return FileImage(file);
        }
      } catch (_) {}
    }
    return null;
  }

  void _showAvatarPickerModal() {
    ImageSourcePickerModal.show(
      context,
      title: 'Foto de Perfil',
      subtitle: 'Elige cómo actualizar tu foto de cuenta',
      hasExistingImage: _avatarPath != null && _avatarPath!.isNotEmpty,
      onSelected: (source) => _pickAvatar(source),
      onRemove: () {
        setState(() => _avatarPath = null);
        _saveProfile();
      },
    );
  }

  Future<void> _saveProfile() async {
    if (_user == null) return;
    setState(() => _isLoading = true);

    try {
      await _authRepo.updateProfile(
        userId: _user!.id,
        name: _nameController.text.trim(),
        phone: _phoneController.text.trim(),
        avatarPath: _avatarPath,
      );

      setState(() {
        _user = _authRepo.currentUser;
        _isEditingProfile = false;
      });

      if (mounted) {
        AppToast.show(context, message: 'Perfil comercial actualizado con éxito', type: ToastType.success);
      }
    } catch (e) {
      if (mounted) {
        AppToast.show(context, message: 'Error: $e', type: ToastType.error);
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _exportBackup() async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await BackupService.instance.exportBackup();
    } catch (e) {
      AppToast.showWith(messenger, message: e.toString().replaceFirst('Exception: ', ''), type: ToastType.info);
    }
  }

  Future<void> _restoreBackup() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AppDialog(
title: '¿Restaurar un respaldo?',
content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Los datos de esta cuenta en este teléfono se reemplazarán por los del archivo. '
              'Lo que no esté en el respaldo se perderá. Te recomendamos exportar un respaldo antes.',
            ),
            // Con la nube activa, la siguiente sincronización vuelve a traer lo que está allá
            if (_isCloudSyncEnabled) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: context.colors.warning.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  'Tienes la sincronización en la nube activa: lo que ya está en la nube volverá '
                  'a aparecer al sincronizar. El respaldo sirve para recuperar datos perdidos, '
                  'no para borrar los que están en la nube.',
                  style: TextStyle(fontSize: AppText.sizeSmall, color: context.colors.warning, height: 1.35),
                ),
              ),
            ],
          ],
        ),
actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Elegir archivo')),
        ],
),
    );
    if (confirmed != true || !mounted) return;

    final messenger = ScaffoldMessenger.of(context);
    try {
      final restored = await BackupService.instance.importBackup();
      if (restored) {
        AppToast.showWith(messenger, message: 'Respaldo restaurado.', type: ToastType.success);
      }
    } catch (e) {
      AppToast.showWith(messenger, message: e.toString().replaceFirst('Exception: ', ''), type: ToastType.error);
    }
  }



  /// Opción A: Confirmación para purgar únicamente los datos en la nube
  Future<void> _showPurgeCloudDialog() async {
    final confirmed = await AppDialog.confirm(
      context: context,
      title: 'Borrar tus datos de la nube',
      message: 'Se borran solo las copias en la nube.\n\n'
          '• Lo que tienes en este equipo no se toca.\n'
          '• La app vuelve a guardar solo en este equipo.',
      icon: Icons.cloud_off_outlined,
      confirmText: 'Borrar de la nube',
      destructive: true,
    );

    if (confirmed == true && _user != null) {
      setState(() => _isLoading = true);
      final ok = await _supabase.purgeCloudDataForUser(_user!.id, _user!.email);
      setState(() {
        _isLoading = false;
        _isCloudSyncEnabled = false;
      });

      if (mounted) {
        AppToast.show(context, message: ok
                ? 'Datos de la nube purgados. Tu aplicación ahora está 100% en modo local privado.'
                : 'Ocurrió un inconveniente al purgar los datos de la nube.', type: ToastType.error);
      }
    }
  }

  /// Opción B: Confirmación para eliminar la cuenta y todos los datos por completo
  Future<void> _showDeleteAccountDialog() async {
    final confirmController = TextEditingController();
    bool canProceed = false;

    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDialogState) {
          return AppDialog(
            icon: Icons.warning_amber_outlined,
            tone: AppTone.danger,
            title: 'Eliminar la cuenta para siempre',
            subtitle: 'No se puede deshacer',
            maxWidth: 440,
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Se borrarán por completo tus negocios, catálogo de productos, registro de ventas, clientes e historial contable tanto de este dispositivo como de la nube.\n\n'
                  'Para confirmar, escribe la palabra "ELIMINAR" a continuación:',
                  style: TextStyle(
                    fontSize: AppText.sizeSmall,
                    height: 1.4,
                    color: context.colors.inkMuted,
                  ),
                ),
                const SizedBox(height: 14),
                TextField(
                  controller: confirmController,
                  autofocus: true,
                  textCapitalization: TextCapitalization.characters,
                  decoration: const InputDecoration(
                    hintText: 'ELIMINAR',
                    border: OutlineInputBorder(),
                  ),
                  onChanged: (val) {
                    setDialogState(() {
                      canProceed = val.trim().toUpperCase() == 'ELIMINAR';
                    });
                  },
                ),
              ],
            ),
            actions: [
              OutlinedButton(
                style: OutlinedButton.styleFrom(
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  side: BorderSide(
                    color: context.colors.lineStrong,
                  ),
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                ),
                onPressed: () => Navigator.pop(ctx),
                child: Text(
                  'Cancelar',
                  style: TextStyle(
                    color: context.colors.inkMuted,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              DangerButton(
                label: 'Eliminar todo',
                icon: Icons.delete_forever_outlined,
                onPressed: canProceed
                    ? () async {
                        Navigator.pop(ctx);
                        if (_user != null) {
                          final messenger = ScaffoldMessenger.of(this.context);
                          setState(() => _isLoading = true);
                          try {
                            await _supabase.deleteAccountCompletely();
                          } catch (e) {
                            if (mounted) {
                              setState(() => _isLoading = false);
                              AppToast.showWith(messenger, message: e.toString().replaceFirst('Exception: ', ''), type: ToastType.info);
                            }
                            return;
                          }
                          if (mounted) {
                            widget.onLogout();
                          }
                        }
                      }
                    : null,
              ),
            ],
          );
        },
      ),
    );
  }

  /// Avisa a las subpantallas abiertas que el estado cambió (nube, sincronización…)
  final _refresh = ValueNotifier<int>(0);

  @override
  void setState(VoidCallback fn) {
    super.setState(fn);
    _refresh.value++;
  }

  String get _roleLabel => Permissions.labelOf(_currentBusinessRole);

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final theme = ThemeController.instance;

    return Scaffold(
      backgroundColor: c.paper,
      body: Stack(
        children: [
          LayoutBuilder(
            builder: (context, constraints) {
              final double hPadding = math.max(AppSpace.lg, (constraints.maxWidth - 720) / 2);
              return ListenableBuilder(
                listenable: theme,
                builder: (context, _) => ListView(
                  padding: EdgeInsets.fromLTRB(
                    hPadding,
                    MediaQuery.of(context).padding.top + AppSpace.lg,
                    hPadding,
                    MediaQuery.of(context).padding.bottom + 96,
                  ),
                  children: [
                    // En escritorio el encabezado de la app ya lo muestra
                    if (MediaQuery.sizeOf(context).width < 850)
                      Padding(
                        padding: const EdgeInsets.only(left: AppSpace.xs, bottom: AppSpace.xl),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('Ajustes', style: TextStyle(fontSize: AppText.sizeDisplay, fontWeight: FontWeight.w800, color: c.ink)),
                            Text('Haz que la app sea tuya.', style: TextStyle(fontSize: AppText.sizeBodyLarge, color: c.inkMuted)),
                          ],
                        ),
                      ),
                    _profileGroup(c),
                    // Mientras el correo no esté verificado (0.18.4)
                    const VerifyEmailNotice(),
                    // Tu negocio a un toque (0.12.0). El modo oscuro vive en Personalización › Apariencia
                    SettingsGroup(label: 'Tu negocio', children: [
                      if (_activeBusiness != null) ...[
                        SettingsRow(
                          leading: BusinessAvatar(business: _activeBusiness!, size: 36),
                          title: _activeBusiness!.name,
                          subtitle: '$_roleLabel · Datos del negocio',
                          onTap: _openBusinessInfo,
                        ),
                        SettingsRow(
                          icon: Icons.groups_2_outlined,
                          title: 'Equipo',
                          subtitle: 'Miembros, permisos e invitación',
                          onTap: () => AppPane.open(context, (_) => EmployeesScreen(business: _activeBusiness!)),
                        ),
                        if (Permissions.can(_currentBusinessRole, Perm.activity))
                          SettingsRow(
                            icon: Icons.history_outlined,
                            title: 'Actividad del equipo',
                            subtitle: 'Quién vendió, cambió precios o ajustó el stock',
                            onTap: () => ActivityScreen.open(context, _activeBusiness!),
                          ),
                        SettingsRow(
                          icon: Icons.widgets_outlined,
                          title: 'Módulos',
                          // Antes «Lo que ofrece Stockealo y dónde está»: no se sabía que la Caja se enciende aquí (0.18.18)
                          subtitle: 'Enciende la Caja y mira lo que trae tu plan',
                          onTap: () => ModulesScreen.open(
                            context,
                            business: _activeBusiness!,
                            canEdit: Permissions.can(_currentBusinessRole, Perm.modules),
                          ),
                        ),
                        ValueListenableBuilder<ProStatus>(
                          valueListenable: ProService.instance.status,
                          builder: (context, pro, _) => SettingsRow(
                            // La corona dorada marca Pro en toda la app
                            leading: Container(
                              width: 36,
                              height: 36,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: AppPalette.proGold.withValues(alpha: 0.16),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: const ProCrown(size: 22),
                            ),
                            title: pro.active ? 'Stockealo ${pro.kindLabel} · activo' : 'Stockealo Pro',
                            subtitle: pro.active ? proUntilText(pro) : 'Tienda en línea, cobro de fiados y más',
                            onTap: () => ProScreen.open(context, _activeBusiness!),
                          ),
                        ),
                      ] else
                        SettingsRow(
                          icon: Icons.storefront_outlined,
                          title: 'Elegir un negocio',
                          subtitle: 'Selecciona o crea uno para empezar',
                          onTap: _openBusinessSelector,
                        ),
                    ]),
                    SettingsGroup(label: 'Personalización', children: [
                      SettingsRow(
                        icon: Icons.palette_outlined,
                        title: 'Apariencia',
                        subtitle: [
                          ThemeController.accentLabel(theme.accentChoice),
                          ThemeController.textScales[theme.textScale]!,
                          if (theme.reduceTransparency) 'Sin transparencias',
                        ].join(' · '),
                        onTap: _openAppearance,
                      ),
                      if (PhoneAlertsService.instance.isSupported)
                        SettingsRow(
                          icon: Icons.notifications_none_outlined,
                          title: 'Avisos',
                          subtitle: [
                            if (_orderAlerts) 'Pedidos',
                            if (_stockAlerts && (_businessRepo.currentActiveBusiness?.stockAlerts ?? true)) 'Stock bajo',
                            if (_summaryAlerts) 'Resumen a las ${_hourLabel(_summaryHour)}',
                          ].join(' · ').ifEmpty('Apagados'),
                          onTap: _openAlerts,
                        )
                      // En la web están los del negocio (0.18.37) y dónde llegan los del celular
                      else
                        SettingsRow(
                          icon: Icons.notifications_none_outlined,
                          title: 'Avisos',
                          subtitle: (_businessRepo.currentActiveBusiness?.stockAlerts ?? true) ? 'Avisos de stock encendidos' : 'Avisos de stock apagados',
                          onTap: _openAlerts,
                        ),
                    ]),
                    SettingsGroup(label: 'Datos', children: [
                      SettingsRow(
                        icon: _isCloudSyncEnabled ? Icons.cloud_done_outlined : Icons.cloud_off_outlined,
                        title: 'Nube y respaldo',
                        subtitle: _isCloudSyncEnabled ? 'Respaldo automático en la nube' : 'Solo en este equipo',
                        onTap: _openData,
                      ),
                    ]),
                    SettingsGroup(label: 'Privacidad y seguridad', children: [
                      SettingsRow(
                        icon: Icons.lock_outline,
                        title: 'Cambiar contraseña',
                        subtitle: 'Tu clave de acceso',
                        onTap: _user == null ? null : () => ChangePasswordDialog.show(context, userId: _user!.id),
                      ),
                      // Bloqueo con PIN o huella (0.16.0, fase 6)
                      SettingsRow(
                        icon: Icons.pin_outlined,
                        title: 'Bloquear la app',
                        // En la web no hay huella (0.16.7, hallazgo 59)
                        subtitle: _lockOn ? 'Pide tu PIN al abrirla' : (kIsWeb ? 'Pide PIN al abrirla' : 'Pide PIN o huella al abrirla'),
                        trailing: Switch(value: _lockOn, onChanged: _toggleLock),
                        onTap: () => _toggleLock(!_lockOn),
                      ),
                      if (_lockOn && _bioAvailable)
                        SettingsRow(
                          icon: Icons.fingerprint,
                          title: 'Usar huella o rostro',
                          subtitle: 'Además del PIN',
                          trailing: Switch(
                            value: _bioOn,
                            onChanged: (v) async {
                              await AppLock.instance.setBio(v);
                              if (mounted) setState(() => _bioOn = v);
                            },
                          ),
                          onTap: () async {
                            await AppLock.instance.setBio(!_bioOn);
                            if (mounted) setState(() => _bioOn = !_bioOn);
                          },
                        ),
                      if (_lockOn)
                        SettingsRow(
                          icon: Icons.timer_outlined,
                          title: 'Bloquear después de',
                          subtitle: _afterLabel(_lockAfter),
                          onTap: _pickAfter,
                        ),
                      // Ley 1581 (0.16.0, fase 5): un Excel con todo lo de tus negocios
                      SettingsRow(
                        icon: Icons.download_outlined,
                        title: 'Descargar todos mis datos',
                        subtitle: 'Un Excel con tu negocio, productos, clientes, ventas…',
                        onTap: _user == null ? null : _downloadMyData,
                      ),
                      SettingsRow(
                        icon: Icons.shield_outlined,
                        title: 'Términos y privacidad',
                        subtitle: 'Cómo cuidamos tus datos',
                        onTap: () => LegalDocumentScreen.show(context),
                      ),
                      SettingsRow(
                        icon: Icons.delete_outline_outlined,
                        // Dice claro qué se borra (0.16.7, hallazgo 54). En la web la única
                        // opción es eliminar la cuenta con todos sus datos
                        title: SupabaseService.cloudSyncForced ? 'Eliminar mi cuenta' : 'Borrar datos',
                        subtitle: SupabaseService.cloudSyncForced
                            ? 'Borra tu cuenta y todos tus datos para siempre'
                            : 'Borrar la copia de la nube o eliminar tu cuenta',
                        danger: true,
                        onTap: _openDeletion,
                      ),
                    ]),
                    SettingsGroup(label: 'Ayuda', children: [
                      SettingsRow(
                        icon: Icons.feedback_outlined,
                        title: 'Sugerencias y fallos',
                        subtitle: 'Cuéntanos qué no funciona o qué te gustaría',
                        onTap: () => FeedbackScreen.open(context, business: _activeBusiness),
                      ),
                    ]),
                    SettingsGroup(label: 'Acerca de', children: [
                      if (!kIsWeb)
                        SettingsRow(
                          icon: Icons.system_update_outlined,
                          title: 'Stockealo $_currentAppVersion',
                          subtitle: 'Buscar actualizaciones',
                          onTap: _isCheckingUpdate ? null : _handleCheckForUpdates,
                          trailing: _isCheckingUpdate
                              ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                              : null,
                        ),
                      SettingsRow(
                        icon: Icons.auto_awesome_outlined,
                        title: 'Novedades',
                        subtitle: 'Lo que trajo cada versión',
                        onTap: () => WhatsNewSheet.show(context),
                      ),
                      SettingsRow(
                        icon: Icons.explore_outlined,
                        title: 'Dónde quedó cada cosa',
                        subtitle: 'Dónde está cada función en el menú',
                        onTap: () => WhereThingsMovedSheet.show(context),
                      ),
                      // «Cerrar sesión» queda solo en «Salir» del menú lateral (decisión D5)
                    ]),
                    Center(
                      child: Text(
                        'Stockealo $_currentAppVersion · Control de inventario',
                        style: TextStyle(fontSize: AppText.sizeCaption, color: c.inkFaint),
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
          // Barra de cambios sin guardar, sobre la barra de pestañas
          Positioned(
            left: 0,
            right: 0,
            bottom: MediaQuery.of(context).padding.bottom,
            child: const PendingChangesBar(useSafeArea: false),
          ),
        ],
      ),
    );
  }

  Widget _profileGroup(StockealoColors c) {
    final user = _user;
    final avatar = _getAvatarImageProvider(_avatarPath);
    final initial = (user?.displayName.isNotEmpty == true ? user!.displayName[0] : 'U').toUpperCase();
    return SettingsGroup(children: [
      Padding(
        padding: const EdgeInsets.all(AppSpace.lg),
        child: Column(
          children: [
            Row(
              children: [
                Semantics(
                  button: true,
                  label: 'Cambiar foto',
                  child: InkWell(
                    onTap: _showAvatarPickerModal,
                    customBorder: const CircleBorder(),
                    child: Stack(
                      children: [
                        CircleAvatar(
                          radius: 28,
                          backgroundColor: c.successSoft,
                          backgroundImage: avatar,
                          child: avatar == null
                              ? Text(initial,
                                  style: TextStyle(fontSize: AppText.sizeHeading, fontWeight: FontWeight.w700, color: c.accent))
                              : null,
                        ),
                        Positioned(
                          bottom: 0,
                          right: 0,
                          child: CircleAvatar(
                            radius: 10,
                            backgroundColor: c.accent,
                            child: Icon(Icons.camera_alt_outlined, color: c.onAccent, size: 11),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: AppSpace.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(user?.displayName ?? 'Comerciante',
                          style: TextStyle(fontSize: AppText.sizeTitle, fontWeight: FontWeight.w700, color: c.ink)),
                      Text(
                        [
                          if (user?.email.isNotEmpty == true) user!.email,
                          if (user?.phone?.isNotEmpty == true) user!.phone!
                        ].join(' · '),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: AppText.sizeSmall, color: c.inkMuted),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: _isEditingProfile ? 'Cancelar' : 'Editar tus datos',
                  icon: Icon(_isEditingProfile ? Icons.close_outlined : Icons.edit_outlined, color: c.inkMuted),
                  onPressed: () => setState(() => _isEditingProfile = !_isEditingProfile),
                ),
              ],
            ),
            if (_isEditingProfile) ...[
              const SizedBox(height: AppSpace.lg),
              TextField(
                controller: _nameController,
                textCapitalization: TextCapitalization.words,
                decoration: const InputDecoration(labelText: 'Nombre', prefixIcon: Icon(Icons.person_outline_outlined)),
              ),
              const SizedBox(height: AppSpace.md),
              PhoneField(
                initialValue: _phoneController.text,
                defaultCountry: deviceCountry(),
                label: 'WhatsApp',
                onChanged: (value) => _phoneController.text = value.e164 ?? '',
              ),
              const SizedBox(height: AppSpace.md),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: _isLoading ? null : _saveProfile,
                  child: _isLoading
                      ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Text('Guardar'),
                ),
              ),
            ],
          ],
        ),
      ),
    ]);
  }

  Future<void> _openBusinessInfo() async {
    // 0.18.9: en el panel, como las demás secciones de Ajustes
    await AppPane.open(context, (_) => BusinessInfoScreen(business: _activeBusiness!, onLogout: widget.onLogout));
    _loadActiveBusiness();
  }

  void _openAppearance() {
    SettingsSubpage.open(
      context,
      title: 'Apariencia',
      refresh: Listenable.merge([ThemeController.instance, _refresh]),
      children: _appearanceChildren,
    );
  }

  List<Widget> _appearanceChildren() {
    final theme = ThemeController.instance;
    final business = _activeBusiness;
    // El color del negocio va aparte, con su nombre: en la paleta se confundía con el rojo, azul…
    final hasBusinessColor =
        AppPalette.fromHex(business?.color) != null && AppPalette.fromHex(business?.color) != AppPalette.brand;
    final choices = <String>[
      'brand',
      for (final color in AppPalette.businessColors.values)
        if (color != AppPalette.brand) AppPalette.toHex(color),
    ];
    return [
      // Un solo interruptor: claro u oscuro (sin «Automático», pedido del dueño).
      // Mientras la persona no elija, se ve como su equipo; al tocarlo queda fijo.
      SettingsGroup(children: [
        Builder(builder: (context) {
          final dark = theme.themeMode == ThemeMode.dark ||
              (theme.themeMode == ThemeMode.system && context.isDarkTheme);
          return SettingsRow.toggle(
            icon: dark ? Icons.dark_mode_outlined : Icons.light_mode_outlined,
            title: 'Modo oscuro',
            subtitle: dark ? 'Activado' : 'Desactivado: la app se ve en modo claro',
            value: dark,
            onChanged: (v) => theme.setThemeModeNow(v ? ThemeMode.dark : ThemeMode.light),
          );
        }),
      ]),
      SettingsPanel(
        label: 'Color del tema',
        value: ThemeController.accentLabel(theme.accentChoice),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (hasBusinessColor) ...[
              InkWell(
                borderRadius: BorderRadius.circular(AppRadius.control),
                onTap: () => theme.setAccentChoice('business'),
                child: Row(
                  children: [
                    _AccentDot(
                      color: theme.accentFor('business'),
                      selected: theme.accentChoice == 'business',
                      label: ThemeController.accentLabel('business'),
                      icon: Icons.storefront_outlined,
                      onTap: () => theme.setAccentChoice('business'),
                    ),
                    const SizedBox(width: AppSpace.sm),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Color de tu negocio',
                              style: TextStyle(fontWeight: FontWeight.w600, color: context.colors.ink)),
                          Text(business?.name ?? '',
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: AppText.sizeSmall, color: context.colors.inkMuted)),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              Divider(height: AppSpace.xl, color: context.colors.line),
            ],
            Wrap(
              spacing: AppSpace.sm,
              runSpacing: AppSpace.sm,
              children: [
                for (final choice in choices)
                  _AccentDot(
                    color: theme.accentFor(choice),
                    selected: theme.accentChoice == choice,
                    label: ThemeController.accentLabel(choice),
                    onTap: () => theme.setAccentChoice(choice),
                  ),
              ],
            ),
          ],
        ),
      ),
      SettingsPanel(
        label: 'Tamaño de letra',
        value: ThemeController.textScales[theme.textScale],
        child: Row(
          children: [
            for (final entry in ThemeController.textScales.entries) ...[
              if (entry.key != ThemeController.textScales.keys.first) const SizedBox(width: AppSpace.sm),
              Expanded(
                child: _TextSizeOption(
                  scale: entry.key,
                  label: entry.value,
                  selected: theme.textScale == entry.key,
                  onTap: () => theme.setTextScale(entry.key),
                ),
              ),
            ],
          ],
        ),
      ),
      SettingsGroup(label: 'Accesibilidad', children: [
        SettingsRow.toggle(
          icon: Icons.blur_off_outlined,
          title: 'Reducir transparencias',
          subtitle: 'Barras sólidas; útil en celulares lentos',
          value: theme.reduceTransparency,
          onChanged: theme.setReduceTransparency,
        ),
      ]),
      // La barra de abajo ya explica cómo guardar; la nota solo sale con cambios pendientes
      if (theme.hasPendingChanges)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpace.lg),
          child: Text(
            'Los cambios se ven al instante. Guárdalos con "Revisar" o vuelve atrás con "Descartar".',
            style: TextStyle(fontSize: AppText.sizeSmall, color: context.colors.inkMuted),
          ),
        ),
    ];
  }

  void _openData() {
    // La copia del día puede haber terminado después de cargar Ajustes
    _loadAutoBackups();
    SettingsSubpage.open(context, title: 'Nube y respaldo', refresh: _refresh, children: () {
      final c = context.colors;
      return [
        SettingsGroup(children: [
          // En la web no se puede apagar: lo que queda solo en el navegador se pierde
          if (SupabaseService.cloudSyncForced)
            const SettingsRow(
              icon: Icons.cloud_done_outlined,
              title: 'Sincronización en la nube',
              subtitle: 'Siempre activa en la web: tus datos quedan guardados en tu cuenta',
            )
          else
            SettingsRow.toggle(
              icon: Icons.cloud_sync_outlined,
              title: 'Sincronización en la nube',
              subtitle: _isCloudSyncEnabled
                  ? 'Respaldo automático y datos compartidos con tu equipo'
                  : 'Tus datos se guardan solo en este equipo',
              value: _isCloudSyncEnabled,
              onChanged: _toggleCloudSync,
            ),
          if (_isCloudSyncEnabled)
            // Dice qué falta por subir; «Sincronizar ahora» reintenta también lo que quedó con error
            ValueListenableBuilder<SyncStatus>(
              valueListenable: SyncQueue.instance.status,
              builder: (context, sync, _) => SettingsRow(
                icon: Icons.sync_outlined,
                title: _isManualSyncing ? 'Sincronizando…' : 'Sincronizar ahora',
                subtitle: sync.failed > 0
                    ? '${sync.failed} ${sync.failed == 1 ? 'cambio no se pudo' : 'cambios no se pudieron'} subir. Toca para reintentar'
                    : sync.pending > 0
                        ? '${sync.pending} ${sync.pending == 1 ? 'cambio espera' : 'cambios esperan'} subir${sync.offline ? ' (sin conexión)' : ''}'
                        : 'Todo está guardado en la nube',
                onTap: _isManualSyncing
                    ? null
                    : () async {
                        await SyncQueue.instance.retryFailed();
                        await _runManualSync();
                      },
                trailing: _isManualSyncing
                    ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                    : null,
              ),
            ),
        ]),
        if (AutoBackupService.instance.isSupported)
          SettingsGroup(label: 'Copias automáticas', children: [
            SettingsRow.toggle(
              icon: Icons.history_outlined,
              title: 'Copia diaria en este celular',
              subtitle: _autoBackupSummary,
              value: _autoBackupEnabled,
              onChanged: _toggleAutoBackup,
            ),
            SettingsRow(
              icon: Icons.save_outlined,
              title: _isBackingUp ? 'Guardando copia…' : 'Hacer una copia ahora',
              subtitle: 'Guarda tus datos tal como están en este momento',
              onTap: _isBackingUp ? null : _backupNow,
              trailing: _isBackingUp
                  ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                  : null,
            ),
            SettingsRow(
              icon: Icons.restore_outlined,
              title: 'Volver a una copia',
              subtitle: 'Deshace un error, como borrar productos sin querer',
              onTap: _pickAutoBackup,
            ),
          ]),
        if (BackupService.instance.isSupported)
          SettingsGroup(label: 'Respaldo en archivo', children: [
            SettingsRow(
              icon: Icons.backup_outlined,
              title: 'Exportar respaldo',
              subtitle: 'Guarda una copia completa en un archivo',
              onTap: _exportBackup,
            ),
            SettingsRow(
              icon: Icons.settings_backup_restore_outlined,
              title: 'Restaurar respaldo',
              subtitle: 'Recupera los datos desde un archivo',
              onTap: _restoreBackup,
            ),
          ]),
        if (!_isCloudSyncEnabled)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpace.lg),
            child: Text(
              'Las copias diarias viven en este celular: si lo pierdes, se pierden con él. '
              'Activa la nube o exporta un respaldo en archivo de vez en cuando.',
              style: TextStyle(fontSize: AppText.sizeSmall, color: c.inkMuted),
            ),
          ),
      ];
    });
  }

  // ---------------------------------------------------------------------------
  // Bloqueo con PIN o huella (0.16.0, fase 6)
  // ---------------------------------------------------------------------------

  Future<String?> _askPin(String title, {String? subtitle}) async {
    final ctrl = TextEditingController();
    String? error;
    final pin = await AppSheet.show<String>(
      context: context,
      title: title,
      subtitle: subtitle,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: ctrl,
              autofocus: true,
              obscureText: true,
              keyboardType: TextInputType.number,
              maxLength: 6,
              textAlign: TextAlign.center,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              decoration: InputDecoration(labelText: 'PIN de 4 a 6 números', errorText: error, counterText: ''),
            ),
            const SizedBox(height: AppSpace.md),
            FilledButton(
              onPressed: () {
                if (!AppLock.validPin(ctrl.text)) {
                  setLocal(() => error = 'Escribe de 4 a 6 números.');
                  return;
                }
                Navigator.pop(ctx, ctrl.text);
              },
              child: const Text('Seguir'),
            ),
          ],
        ),
      ),
    );
    ctrl.dispose();
    return pin;
  }

  Future<void> _toggleLock(bool on) async {
    final lock = AppLock.instance;
    if (!on) {
      await lock.disable();
      if (mounted) setState(() => _lockOn = false);
      return;
    }
    final first = await _askPin('Crea tu PIN', subtitle: 'Lo pediremos al abrir la app. Si lo olvidas, entras con tu contraseña.');
    if (first == null || !mounted) return;
    final again = await _askPin('Repite tu PIN');
    if (again == null || !mounted) return;
    if (again != first) {
      AppToast.show(context, message: 'Los PIN no coinciden. Inténtalo otra vez.', type: ToastType.warning);
      return;
    }
    await lock.enable(first);
    final bio = await lock.bioAvailable();
    if (!mounted) return;
    setState(() {
      _lockOn = true;
      _bioAvailable = bio;
    });
    AppToast.show(context, message: 'Listo: la app pedirá tu PIN.', type: ToastType.success);
  }

  Future<void> _loadLock() async {
    final lock = AppLock.instance;
    final on = await lock.isOn(), bio = await lock.bioOn(), after = await lock.afterMinutes(), avail = await lock.bioAvailable();
    if (mounted) {
      setState(() {
        _lockOn = on;
        _bioOn = bio;
        _lockAfter = after;
        _bioAvailable = avail;
      });
    }
  }

  String _afterLabel(int m) => m == 0 ? 'Apenas salgo' : '$m ${m == 1 ? 'minuto' : 'minutos'} fuera';

  Future<void> _pickAfter() async {
    final picked = await AppSheet.show<int>(
      context: context,
      title: 'Bloquear después de',
      builder: (ctx) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final m in AppLock.afterOptions)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(_afterLabel(m)),
              trailing: m == _lockAfter ? const Icon(Icons.check) : null,
              onTap: () => Navigator.pop(ctx, m),
            ),
        ],
      ),
    );
    if (picked == null) return;
    await AppLock.instance.setAfter(picked);
    if (mounted) setState(() => _lockAfter = picked);
  }

  Future<void> _downloadMyData() async {
    final user = _user;
    if (user == null) return;
    AppToast.show(context, message: 'Preparando tus datos…', type: ToastType.info);
    try {
      final rows = await PersonalDataExport.instance.exportAndShare(userId: user.id, userEmail: user.email);
      if (!mounted) return;
      final total = rows.values.fold<int>(0, (s, v) => s + v);
      AppToast.show(context, message: 'Listo: ${rows.length} hojas, $total filas.', type: ToastType.success);
    } catch (e) {
      if (mounted) AppToast.show(context, message: 'No se pudo preparar el archivo: $e', type: ToastType.error);
    }
  }

  void _openDeletion() {
    SettingsSubpage.open(context, title: SupabaseService.cloudSyncForced ? 'Eliminar mi cuenta' : 'Borrar datos', children: () {
      return [
        SettingsGroup(children: [
          // En la web la nube es la copia principal: purgarla dejaría los datos solo en el navegador
          if (!SupabaseService.cloudSyncForced)
            SettingsRow(
              icon: Icons.cloud_off_outlined,
              title: 'Purgar datos de la nube',
              subtitle: 'Borra la copia en la nube y conserva la de este equipo',
              danger: true,
              onTap: _showPurgeCloudDialog,
            ),
          SettingsRow(
            icon: Icons.delete_forever_outlined,
            title: 'Eliminar cuenta y datos',
            subtitle: 'Borra todo para siempre, en la nube y en este equipo',
            danger: true,
            onTap: _showDeleteAccountDialog,
          ),
        ]),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpace.lg),
          child: Text(
            'Antes de borrar te pediremos confirmarlo. Eliminar la cuenta no se puede deshacer.',
            style: TextStyle(fontSize: AppText.sizeSmall, color: context.colors.inkMuted),
          ),
        ),
      ];
    });
  }
}

/// Círculo para elegir el color de la app
class _AccentDot extends StatelessWidget {
  final Color color;
  final bool selected;
  final String label;
  final IconData? icon;
  final VoidCallback onTap;

  const _AccentDot({required this.color, required this.selected, required this.label, this.icon, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Tooltip(
      message: label,
      child: Semantics(
        button: true,
        selected: selected,
        label: 'Color $label',
        child: InkResponse(
          onTap: onTap,
          radius: 28,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            width: 48,
            height: 48,
            padding: const EdgeInsets.all(3),
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(color: selected ? color : Colors.transparent, width: 2.5),
            ),
            child: Container(
              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
              child: selected
                  ? Icon(Icons.check_outlined, color: c.onAccent, size: 20)
                  : (icon != null ? Icon(icon, color: Colors.white, size: 18) : null),
            ),
          ),
        ),
      ),
    );
  }
}

/// Opción "Aa" de tamaño de letra
class _TextSizeOption extends StatelessWidget {
  final double scale;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _TextSizeOption({required this.scale, required this.label, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Semantics(
      button: true,
      selected: selected,
      label: 'Letra $label',
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppRadius.control),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          height: 56,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected ? c.accent.withValues(alpha: 0.12) : c.surfaceMuted,
            borderRadius: BorderRadius.circular(AppRadius.control),
            border: Border.all(color: selected ? c.accent : Colors.transparent, width: 1.5),
          ),
          // Sin escalar: cada opción muestra su tamaño real, no el elegido
          child: MediaQuery.withNoTextScaling(
            child: Text(
              'Aa',
              style: TextStyle(
                fontSize: AppText.sizeTitle * scale,
                fontWeight: FontWeight.w700,
                color: selected ? c.accent : c.ink,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

extension on String {
  String ifEmpty(String fallback) => isEmpty ? fallback : this;
}
