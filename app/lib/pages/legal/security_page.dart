import 'package:flutter/material.dart';

import 'legal_scaffold.dart';

/// Public Security overview at `/security`. Describes how Anvatrix protects
/// customer, sales and HR data. Keep this in sync with the platform's actual
/// controls as they mature.
class SecurityPage extends StatelessWidget {
  const SecurityPage({super.key});

  @override
  Widget build(BuildContext context) {
    return const LegalScaffold(
      title: 'Security',
      lastUpdated: '29 May 2026',
      intro:
          'Security is foundational to Anvatrix. We handle sensitive customer, '
          'sales and HR data, so we apply layered technical and organisational '
          'controls to protect it. This page summarises our key practices, '
          'which we continue to strengthen as the platform matures.',
      blocks: [
        LegalBlock(
          'Data encryption',
          paragraphs: [
            'Data is encrypted in transit using TLS. Data at rest is encrypted '
                'by our managed database and storage providers, helping protect '
                'it even at the infrastructure layer.',
          ],
        ),
        LegalBlock(
          'Multi-tenant isolation',
          paragraphs: [
            'Anvatrix is multi-tenant. We enforce tenant isolation at the '
                'database layer using PostgreSQL Row-Level Security (RLS), so '
                'one customer\'s workspace cannot read or modify another '
                'customer\'s data.',
          ],
        ),
        LegalBlock(
          'Authentication & access control',
          bullets: [
            'Passwords are stored using strong one-way hashing — never in plain '
                'text.',
            'Sessions use access and refresh tokens with expiry.',
            'Email verification (a one-time passcode) confirms ownership of '
                'your email address at sign-up.',
            'Role-based access controls limit what each member can do inside a '
                'workspace.',
            'Internal access to production data follows the principle of least '
                'privilege, granted only on a need-to-know basis.',
          ],
        ),
        LegalBlock(
          'Infrastructure',
          paragraphs: [
            'Anvatrix is built on reputable managed providers — Neon for '
                'PostgreSQL, Cloudflare for storage and network, and Firebase '
                'for push notifications. These providers maintain their own '
                'industry-standard security and compliance programmes.',
          ],
        ),
        LegalBlock(
          'Payments',
          paragraphs: [
            'Payments are handled by Razorpay, a PCI-DSS compliant payment '
                'provider. Anvatrix does not store full card numbers on its '
                'servers.',
          ],
        ),
        LegalBlock(
          'Backups & recovery',
          paragraphs: [
            'We maintain automated backups and work to verify that data can be '
                'restored, so we can recover from incidents with minimal '
                'disruption.',
          ],
        ),
        LegalBlock(
          'Monitoring & logging',
          paragraphs: [
            'We log key events and monitor the Service for anomalies and abuse. '
                'Audit trails help us investigate issues and respond quickly.',
          ],
        ),
        LegalBlock(
          'Responsible disclosure',
          paragraphs: [
            'If you believe you have found a security vulnerability, please '
                'email admin@anvatrix.org. We ask that you give us a '
                'reasonable opportunity to investigate and address the issue '
                'before any public disclosure. We appreciate good-faith '
                'security research.',
          ],
        ),
        LegalBlock(
          'Your role in security',
          bullets: [
            'Use a strong, unique password that you don\'t reuse on other '
                'sites.',
            'Keep your devices and email account secure.',
            'Invite only people you trust and grant the minimum role they '
                'need.',
            'Report anything suspicious to admin@anvatrix.org.',
          ],
        ),
      ],
      // ── हिंदी (Hindi) — DPDP §10.11. Toggle the "हिंदी" pill to read this. ──
      titleHi: 'सुरक्षा',
      lastUpdatedHi: '29 मई 2026',
      introHi:
          'सुरक्षा Anvatrix की नींव है। हम संवेदनशील ग्राहक, सेल्स और HR डेटा को '
          'संभालते हैं, इसलिए इसकी सुरक्षा के लिए हम स्तरित (layered) तकनीकी और '
          'संगठनात्मक नियंत्रण लागू करते हैं। यह पृष्ठ हमारी प्रमुख प्रथाओं का '
          'सारांश देता है, जिन्हें प्लेटफ़ॉर्म के परिपक्व होने के साथ हम लगातार '
          'मज़बूत करते रहते हैं।',
      blocksHi: [
        LegalBlock(
          'डेटा एन्क्रिप्शन',
          paragraphs: [
            'डेटा भेजे जाते समय (in transit) TLS का उपयोग करके एन्क्रिप्ट किया '
                'जाता है। संग्रहीत डेटा (at rest) को हमारे मैनेज्ड डेटाबेस और '
                'स्टोरेज प्रदाताओं द्वारा एन्क्रिप्ट किया जाता है, जो इसे '
                'इंफ्रास्ट्रक्चर स्तर पर भी सुरक्षित रखने में मदद करता है।',
          ],
        ),
        LegalBlock(
          'मल्टी-टेनेंट पृथक्करण',
          paragraphs: [
            'Anvatrix मल्टी-टेनेंट है। हम डेटाबेस स्तर पर PostgreSQL Row-Level '
                'Security (RLS) के माध्यम से टेनेंट पृथक्करण लागू करते हैं, ताकि '
                'एक ग्राहक का वर्कस्पेस दूसरे ग्राहक के डेटा को न पढ़ सके और न ही '
                'बदल सके।',
          ],
        ),
        LegalBlock(
          'प्रमाणीकरण और एक्सेस नियंत्रण',
          bullets: [
            'पासवर्ड मज़बूत वन-वे हैशिंग का उपयोग करके संग्रहीत किए जाते हैं — '
                'कभी भी सादे टेक्स्ट में नहीं।',
            'सेशन समाप्ति-अवधि वाले एक्सेस और रिफ़्रेश टोकन का उपयोग करते हैं।',
            'साइन-अप के समय ईमेल सत्यापन (एक वन-टाइम पासकोड) आपके ईमेल पते के '
                'स्वामित्व की पुष्टि करता है।',
            'भूमिका-आधारित एक्सेस नियंत्रण यह सीमित करते हैं कि प्रत्येक सदस्य '
                'वर्कस्पेस के भीतर क्या कर सकता है।',
            'प्रोडक्शन डेटा तक आंतरिक पहुँच न्यूनतम-विशेषाधिकार के सिद्धांत का '
                'पालन करती है, जो केवल आवश्यकता के आधार पर दी जाती है।',
          ],
        ),
        LegalBlock(
          'इंफ्रास्ट्रक्चर',
          paragraphs: [
            'Anvatrix प्रतिष्ठित मैनेज्ड प्रदाताओं पर बना है — PostgreSQL के लिए '
                'Neon, स्टोरेज और नेटवर्क के लिए Cloudflare, और पुश नोटिफ़िकेशन '
                'के लिए Firebase। ये प्रदाता अपने स्वयं के उद्योग-मानक सुरक्षा और '
                'अनुपालन कार्यक्रम बनाए रखते हैं।',
          ],
        ),
        LegalBlock(
          'भुगतान',
          paragraphs: [
            'भुगतान Razorpay द्वारा संभाले जाते हैं, जो एक PCI-DSS अनुपालक भुगतान '
                'प्रदाता है। Anvatrix अपने सर्वर पर पूरे कार्ड नंबर संग्रहीत नहीं '
                'करता।',
          ],
        ),
        LegalBlock(
          'बैकअप और रिकवरी',
          paragraphs: [
            'हम स्वचालित बैकअप बनाए रखते हैं और यह सत्यापित करने का प्रयास करते '
                'हैं कि डेटा को पुनर्स्थापित किया जा सकता है, ताकि हम न्यूनतम बाधा '
                'के साथ घटनाओं से उबर सकें।',
          ],
        ),
        LegalBlock(
          'निगरानी और लॉगिंग',
          paragraphs: [
            'हम प्रमुख घटनाओं को लॉग करते हैं और असामान्यताओं तथा दुरुपयोग के लिए '
                'सेवा की निगरानी करते हैं। ऑडिट ट्रेल हमें समस्याओं की जाँच करने '
                'और तेज़ी से प्रतिक्रिया देने में मदद करते हैं।',
          ],
        ),
        LegalBlock(
          'ज़िम्मेदार प्रकटीकरण',
          paragraphs: [
            'यदि आपको लगता है कि आपने कोई सुरक्षा भेद्यता (vulnerability) खोजी है, '
                'तो कृपया admin@anvatrix.org पर ईमेल करें। हमारा अनुरोध है कि '
                'किसी भी सार्वजनिक प्रकटीकरण से पहले आप हमें समस्या की जाँच करने '
                'और उसे ठीक करने का उचित अवसर दें। हम सद्भावनापूर्ण सुरक्षा '
                'अनुसंधान की सराहना करते हैं।',
          ],
        ),
        LegalBlock(
          'सुरक्षा में आपकी भूमिका',
          bullets: [
            'एक मज़बूत, अद्वितीय पासवर्ड का उपयोग करें जिसे आप अन्य साइटों पर '
                'दोबारा इस्तेमाल न करें।',
            'अपने डिवाइस और ईमेल खाते को सुरक्षित रखें।',
            'केवल उन लोगों को आमंत्रित करें जिन पर आप भरोसा करते हैं और उन्हें '
                'केवल उतनी ही भूमिका दें जितनी उन्हें चाहिए।',
            'किसी भी संदिग्ध चीज़ की सूचना admin@anvatrix.org पर दें।',
          ],
        ),
      ],
    );
  }
}
