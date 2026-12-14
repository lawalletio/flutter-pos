import 'tokens.dart';
import 'ui.dart';
import 'widgets.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

/// POS numpad. Emits digit strings ('0'–'9') and a backspace signal.
class Numpad extends StatelessWidget {
  final void Function(String digit) onDigit;
  final VoidCallback onBackspace;
  const Numpad({super.key, required this.onDigit, required this.onBackspace});

  @override
  Widget build(BuildContext context) {
    final keys = ['1', '2', '3', '4', '5', '6', '7', '8', '9', '00', '0', '⌫'];
    return GridView.count(
      crossAxisCount: 3,
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      childAspectRatio: 1.45,
      mainAxisSpacing: LwSpace.s2,
      crossAxisSpacing: LwSpace.s2,
      children: keys.map((k) {
        if (k.isEmpty) return const SizedBox.shrink();
        final isBack = k == '⌫';
        return LwGlass(
          onTap: () => isBack ? onBackspace() : onDigit(k),
          child: Center(
            child: isBack
                ? const Icon(LucideIcons.delete, size: 28)
                : Text(k,
                    style: const TextStyle(
                        fontSize: 30, fontWeight: FontWeight.w600)),
          ),
        );
      }).toList(),
    );
  }
}
