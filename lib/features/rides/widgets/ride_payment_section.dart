import 'package:flutter/material.dart';
import '../../../core/theme/app_colors.dart';
import '../ride_provider.dart';

/// "Did you receive the fare?" on the completed-ride sheet
class RidePaymentSection extends StatelessWidget {
  final double amount;
  final PaymentOutcome? outcome;
  final bool isBusy;
  final ValueChanged<bool> onAnswer; // true = cash received

  const RidePaymentSection({super.key, required this.amount, required this.outcome, required this.isBusy, required this.onAnswer});

  String get _rupees => '₹${amount % 1 == 0 ? amount.toStringAsFixed(0) : amount.toStringAsFixed(2)}';

  Future<void> _askNotReceived(BuildContext context) async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('$_rupees not received?'),
        content: Text(
          'The rider will have to pay $_rupees online before booking the next ride. '
          'When they pay, the fare will come to your wallet.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Go back')),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Yes, not received', style: TextStyle(color: AppColors.error)),
          ),
        ],
      ),
    );
    if (sure == true) onAnswer(false);
  }

  @override
  Widget build(BuildContext context) {
    switch (outcome) {
      case PaymentOutcome.online:
        return _status(Icons.verified_rounded, AppColors.success, 'Paid online. Do not collect cash.');
      case PaymentOutcome.cash:
        return _status(Icons.payments_rounded, AppColors.success, 'Cash received: $_rupees');
      case PaymentOutcome.notReceived:
        return Column(
          children: [
            _status(Icons.error_outline_rounded, AppColors.error, 'Not received: $_rupees. The rider has been asked to pay.'),
            TextButton(onPressed: isBusy ? null : () => onAnswer(true), child: const Text('Rider paid cash now')),
          ],
        );
      case null:
        return Column(
          children: [
            Text('Did you receive $_rupees?', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: ElevatedButton(
                    style: ElevatedButton.styleFrom(minimumSize: const Size(0, 46), backgroundColor: AppColors.success),
                    onPressed: isBusy ? null : () => onAnswer(true),
                    child: const FittedBox(child: Text('Cash received', style: TextStyle(color: Colors.white))),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, 46),
                      foregroundColor: AppColors.error,
                      side: const BorderSide(color: AppColors.error),
                    ),
                    onPressed: isBusy ? null : () => _askNotReceived(context),
                    child: const FittedBox(child: Text('Not received')),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            const Text(
              'If the rider is paying online, please wait. It will show here.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
            ),
          ],
        );
    }
  }

  Widget _status(IconData icon, Color color, String text) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: [
          Icon(icon, color: color, size: 20),
          const SizedBox(width: 10),
          Expanded(child: Text(text, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600))),
        ],
      ),
    );
  }
}
