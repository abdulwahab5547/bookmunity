import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../design/brutal_widgets.dart';

/// The Terms of Use and Privacy Policy live on the website.
final termsUrl = Uri.parse('https://bookmunity.vercel.app/terms');
final privacyUrl = Uri.parse('https://bookmunity.vercel.app/privacy');

/// Opens a legal page in an in-app browser tab.
Future<void> openLegalPage(BuildContext context, Uri url) async {
  final messenger = ScaffoldMessenger.of(context);
  var opened = false;
  try {
    opened = await launchUrl(url, mode: LaunchMode.inAppBrowserView);
  } catch (_) {}
  if (!opened) {
    messenger.showSnackBar(
      SnackBar(content: Text('Could not open the page. Visit $url')),
    );
  }
}

/// A required "I agree to the Terms of Use and Privacy Policy" checkbox.
/// Put it inside a [Form]: validation fails until it is ticked.
class TermsAgreementField extends FormField<bool> {
  TermsAgreementField({super.key})
    : super(
        initialValue: false,
        validator: (value) => value == true
            ? null
            : 'Please agree to the Terms of Use and Privacy Policy.',
        builder: (field) => _TermsAgreement(field: field),
      );
}

class _TermsAgreement extends StatefulWidget {
  const _TermsAgreement({required this.field});

  final FormFieldState<bool> field;

  @override
  State<_TermsAgreement> createState() => _TermsAgreementState();
}

class _TermsAgreementState extends State<_TermsAgreement> {
  late final _terms = TapGestureRecognizer()
    ..onTap = () => openLegalPage(context, termsUrl);
  late final _privacy = TapGestureRecognizer()
    ..onTap = () => openLegalPage(context, privacyUrl);

  @override
  void dispose() {
    _terms.dispose();
    _privacy.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final field = widget.field;
    final link = TextStyle(
      color: theme.colorScheme.primary,
      decoration: TextDecoration.underline,
      fontWeight: FontWeight.w700,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Checkbox(
              value: field.value ?? false,
              onChanged: (value) => field.didChange(value ?? false),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text.rich(
                  TextSpan(
                    style: theme.textTheme.bodyMedium,
                    children: [
                      const TextSpan(
                        text: 'I am 13 or older and agree to the ',
                      ),
                      TextSpan(
                        text: 'Terms of Use',
                        style: link,
                        recognizer: _terms,
                      ),
                      const TextSpan(text: ' and '),
                      TextSpan(
                        text: 'Privacy Policy',
                        style: link,
                        recognizer: _privacy,
                      ),
                      const TextSpan(text: ', including the community rules.'),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
        if (field.hasError)
          Padding(
            padding: const EdgeInsets.only(left: 12, top: 4),
            child: Text(
              field.errorText!,
              style: TextStyle(color: theme.colorScheme.error, fontSize: 13),
            ),
          ),
      ],
    );
  }
}

/// "About" rows in Settings linking to the Terms and Privacy Policy.
class LegalLinksSection extends StatelessWidget {
  const LegalLinksSection({super.key});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SectionLabel('About'),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.description_outlined),
          title: const Text('Terms of Use'),
          subtitle: const Text('Including the community rules'),
          trailing: const Icon(Icons.open_in_new),
          onTap: () => openLegalPage(context, termsUrl),
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.privacy_tip_outlined),
          title: const Text('Privacy Policy'),
          trailing: const Icon(Icons.open_in_new),
          onTap: () => openLegalPage(context, privacyUrl),
        ),
      ],
    );
  }
}
