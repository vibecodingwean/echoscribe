import 'package:flutter/material.dart';
import 'package:echoscribe/models/enums.dart';

/// Keeps all three output choices available on narrow phones and in landscape.
class OutputModeSelector extends StatelessWidget {
  const OutputModeSelector({
    super.key,
    required this.selected,
    this.busy = false,
    required this.supportsTextGeneration,
    required this.onSelected,
  });

  final OutputMode selected;
  final bool busy;
  final bool supportsTextGeneration;
  final ValueChanged<OutputMode> onSelected;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    const modes = [
      (OutputMode.transcription, Icons.short_text, 'Transcription'),
      (OutputMode.polish, Icons.auto_fix_high, 'Polish'),
      (OutputMode.summary, Icons.summarize, 'Summary'),
    ];
    return LayoutBuilder(builder: (context, constraints) {
      final compact = constraints.maxWidth < 390;
      return Opacity(
          opacity: busy ? 0.65 : 1,
          child: Row(
            children: [
              for (final (mode, icon, label) in modes) ...[
                if (mode != OutputMode.transcription) const SizedBox(width: 6),
                Expanded(
                  child: Tooltip(
                    message: mode != OutputMode.transcription &&
                            !supportsTextGeneration
                        ? 'This provider does not support $label'
                        : label,
                    child: Material(
                      color: selected == mode
                          ? colors.primary
                          : colors.surfaceContainerHigh,
                      borderRadius: BorderRadius.circular(12),
                      child: InkWell(
                        key: ValueKey('output-mode-${mode.name}'),
                        borderRadius: BorderRadius.circular(12),
                        onTap: !busy &&
                                (mode == OutputMode.transcription ||
                                    supportsTextGeneration)
                            ? () => onSelected(mode)
                            : null,
                        child: SizedBox(
                          height: compact ? 58 : 48,
                          child: IconTheme(
                            data: IconThemeData(
                              color: mode != OutputMode.transcription &&
                                      !supportsTextGeneration
                                  ? colors.onSurface.withValues(alpha: 0.38)
                                  : selected == mode
                                      ? colors.onPrimary
                                      : colors.onSurface,
                            ),
                            child: DefaultTextStyle(
                              style: TextStyle(
                                color: mode != OutputMode.transcription &&
                                        !supportsTextGeneration
                                    ? colors.onSurface.withValues(alpha: 0.38)
                                    : selected == mode
                                        ? colors.onPrimary
                                        : colors.onSurface,
                              ),
                              child: compact
                                  ? Column(
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      children: [
                                        Icon(icon, size: 19),
                                        Text(label,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style:
                                                const TextStyle(fontSize: 11)),
                                      ],
                                    )
                                  : Row(
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      children: [
                                        Icon(icon, size: 18),
                                        const SizedBox(width: 4),
                                        Flexible(
                                          child: Text(label,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis),
                                        ),
                                      ],
                                    ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ));
    });
  }
}
