import 'package:flutter/widgets.dart';

import '../../../../core/utils/currency_formatter.dart';
import '../../../../core/widgets/app_toast.dart';

/// Cuánta plata hay que entregarle al cliente al anular, devolver o cambiar un fiado que ya
/// tenía abono (0.18.38). Dura más que los otros avisos: hay que leer el valor.
void showHandBack(BuildContext context, double amount, {String? title}) => AppToast.show(
      context,
      title: title,
      message: 'Entrégale ${CurrencyFormatter.format(amount)} y anótalo en Caja como salida.',
      type: ToastType.warning,
      duration: const Duration(seconds: 10),
    );
