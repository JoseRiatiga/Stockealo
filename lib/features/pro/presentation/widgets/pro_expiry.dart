import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../../../core/database/app_database.dart';
import '../../../../core/design/status_pill.dart';
import '../../../../core/theme/app_tokens.dart';
import '../../../business/models/business.dart';
import '../../data/pro_service.dart';
import '../screens/pro_screen.dart';

/// Aviso de vencimiento del Pro (0.15.0; 0.18.20 sale a Inicio y al globito del menú):
/// 7 días antes y hasta 15 días después de vencer. null si no hay nada que avisar.
({String title, String detail, AppTone tone, bool expired})? proExpiryNotice(ProStatus s, DateTime? endedAt, DateTime now) {
  // La fecha se arma solo si hay aviso (sin Pro por vencer no hace falta el idioma)
  String fmt(DateTime d) => DateFormat("d 'de' MMMM", 'es_CO').format(d);
  // Con Pro Servicios se avisa por su propia fecha, aunque después siga un Pro (24 nov)
  final ends = s.planEndsAt;
  if (s.active && ends != null) {
    final days = ends.difference(now).inHours / 24;
    if (days > 7) return null;
    final n = days.ceil();
    final keepsPro = s.proAfterServices != null || (s.services && s.endsAt == null);
    return (
      title: n <= 1 ? 'Tu ${s.kindLabel} vence mañana' : 'Tu ${s.kindLabel} vence en $n días',
      detail: keepsPro
          ? 'Vence el ${fmt(ends)}. Después sigues con Pro, pero sin Servicios. Renuévalo para no perder sus beneficios.'
          : 'Vence el ${fmt(ends)}. Renuévalo para no perder todos los beneficios de Pro.',
      tone: AppTone.warning,
      expired: false,
    );
  }
  if (!s.active && endedAt != null && now.difference(endedAt).inDays <= 15) {
    return (
      title: 'Tu Pro venció el ${fmt(endedAt)}',
      detail: 'La tienda en línea y los recordatorios de cobro están en pausa. Al renovar vuelven solos.',
      tone: AppTone.danger,
      expired: true,
    );
  }
  return null;
}

/// Globito del menú, sobre el nombre (0.18.20, idea del dueño): solo el dueño, solo
/// cuando el Pro está por vencer. Con la equis se esconde hasta el día siguiente. Lo
/// vencido no va aquí: queda fijo en «Necesita atención» del Inicio.
class ProExpiryBubble extends StatefulWidget {
  final Business business;
  const ProExpiryBubble({super.key, required this.business});

  static String _key(String businessId) => 'pro_bubble_closed_$businessId';

  static String _today(DateTime now) => DateFormat('yyyy-MM-dd').format(now);

  @override
  State<ProExpiryBubble> createState() => _ProExpiryBubbleState();
}

class _ProExpiryBubbleState extends State<ProExpiryBubble> {
  bool _closedToday = true;

  @override
  void initState() {
    super.initState();
    _check();
  }

  @override
  void didUpdateWidget(ProExpiryBubble old) {
    super.didUpdateWidget(old);
    if (old.business.id != widget.business.id) _check();
  }

  Future<void> _check() async {
    String? closed;
    try {
      closed = await AppDatabase.instance.getSetting(ProExpiryBubble._key(widget.business.id));
    } catch (_) {}
    if (mounted) setState(() => _closedToday = closed == ProExpiryBubble._today(DateTime.now()));
  }

  Future<void> _close() async {
    setState(() => _closedToday = true);
    try {
      await AppDatabase.instance.setSetting(ProExpiryBubble._key(widget.business.id), ProExpiryBubble._today(DateTime.now()));
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ProStatus>(
      valueListenable: ProService.instance.status,
      builder: (context, s, _) {
        final notice = proExpiryNotice(s, null, DateTime.now());
        if (_closedToday || notice == null || notice.expired) return const SizedBox.shrink();
        final c = context.colors;
        final t = ToneColors.of(context, notice.tone);
        return Padding(
          padding: const EdgeInsets.fromLTRB(AppSpace.md, 0, AppSpace.md, AppSpace.sm),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Material(
                color: c.surface,
                elevation: 3,
                shadowColor: c.ink.withValues(alpha: 0.18),
                borderRadius: BorderRadius.circular(AppRadius.card),
                child: InkWell(
                  borderRadius: BorderRadius.circular(AppRadius.card),
                  onTap: () => ProScreen.open(context, widget.business),
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(AppSpace.md, AppSpace.sm, AppSpace.xs, AppSpace.sm),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(AppRadius.card),
                      border: Border.all(color: t.strong.withValues(alpha: 0.35)),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(notice.title, style: AppText.small(context, weight: FontWeight.w700, color: c.ink)),
                              const SizedBox(height: 2),
                              Text(notice.detail, style: AppText.caption(context)),
                              const SizedBox(height: AppSpace.xs),
                              StatusPill('Renovar', tone: notice.tone, compact: true),
                            ],
                          ),
                        ),
                        IconButton(
                          tooltip: 'Cerrar hasta mañana',
                          visualDensity: VisualDensity.compact,
                          icon: Icon(Icons.close, size: 16, color: c.inkMuted),
                          onPressed: _close,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              // La colita del globito, hacia el nombre
              Padding(
                padding: const EdgeInsets.only(left: AppSpace.lg),
                child: CustomPaint(size: const Size(14, 7), painter: _TailPainter(c.surface, t.strong.withValues(alpha: 0.35))),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _TailPainter extends CustomPainter {
  final Color fill;
  final Color line;
  const _TailPainter(this.fill, this.line);

  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..moveTo(0, 0)
      ..lineTo(size.width / 2, size.height)
      ..lineTo(size.width, 0);
    canvas.drawPath(path, Paint()..color = fill);
    canvas.drawPath(path, Paint()
      ..color = line
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1);
  }

  @override
  bool shouldRepaint(_TailPainter old) => old.fill != fill || old.line != line;
}
