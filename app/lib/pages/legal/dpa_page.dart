import 'package:flutter/material.dart';

import 'legal_scaffold.dart';

/// Public Data Processing Agreement (DPA) template at `/dpa`. Starter copy for a
/// multi-tenant CRM + HRMS serving the Indian market under the Digital Personal
/// Data Protection Act, 2023. Read-only template — per-tenant variables, signature
/// and acceptance tracking are out of scope for V1. Have it reviewed by a legal
/// professional before launch.
class DpaPage extends StatelessWidget {
  const DpaPage({super.key});

  @override
  Widget build(BuildContext context) {
    return const LegalScaffold(
      title: 'Data Processing Agreement',
      lastUpdated: 'Version 2.1 · 7 July 2026',
      intro:
          'This Data Processing Agreement ("DPA") template describes how '
          'Anvatrix processes personal data on behalf of its customers under '
          'the Digital Personal Data Protection Act, 2023 ("DPDP Act"). It '
          'forms part of the agreement between Anvatrix and each customer '
          '("Customer") who uses the Service. This page is a reference '
          'template; a counter-signed copy is available to customers on request.',
      blocks: [
        LegalBlock(
          '1. Roles of the parties',
          paragraphs: [
            'Anvatrix plays two distinct roles depending on whose data is '
                'involved:',
          ],
          bullets: [
            'For the leads, contacts, customers and employee records a Customer '
                'stores in the Service, the Customer is the Data Fiduciary (it '
                'decides why and how the data is processed) and Anvatrix is the '
                'Data Processor, acting only on the Customer\'s documented '
                'instructions.',
            'For the Customer\'s own account-holder data (the names, work '
                'emails and login details of its admins and team members), '
                'Anvatrix is the Data Fiduciary.',
          ],
        ),
        LegalBlock(
          '2. Scope & instructions',
          paragraphs: [
            'Anvatrix processes Customer personal data only to provide and '
                'support the Service, as instructed by the Customer through the '
                'product\'s features and settings, and as required by '
                'applicable law. Anvatrix does not sell Customer personal data '
                'and does not use it for its own marketing.',
          ],
        ),
        LegalBlock(
          '3. Multi-tenant isolation & security',
          paragraphs: [
            'Each Customer\'s data is isolated at the database layer using '
                'PostgreSQL Row-Level Security (RLS), so one Customer cannot '
                'access another\'s data. Anvatrix applies encryption in transit '
                'and at rest, role-based access controls and least-privilege '
                'database roles. See our Security page for details.',
          ],
        ),
        LegalBlock(
          '4. Sub-processors',
          paragraphs: [
            'Anvatrix uses the following sub-processors to deliver the Service. '
                'They process data on Anvatrix\'s behalf under appropriate '
                'contractual safeguards:',
          ],
          bullets: [
            'Neon — managed PostgreSQL database hosting. The primary database '
                'is hosted in Singapore (ap-southeast-1).',
            'Cloudflare R2 — file and object storage (call recordings, imports, exports).',
            'Google Firebase Cloud Messaging — push notifications.',
            'Razorpay — payment processing (India).',
            'Resend — transactional email delivery.',
            'Meta Platforms — WhatsApp Business messaging and Facebook Lead Ads, for connected channels.',
            'MSG91 — SMS and OTP delivery, where enabled.',
          ],
        ),
        LegalBlock(
          '5. Data location & transfers',
          paragraphs: [
            'As noted above, the primary database is currently hosted in '
                'Singapore. Where personal data is processed outside India, '
                'Anvatrix relies on contractual safeguards with its '
                'sub-processors, and will comply with any restrictions on '
                'cross-border transfer notified by the Central Government under '
                'the DPDP Act.',
          ],
        ),
        LegalBlock(
          '6. Personal-data breach notification',
          paragraphs: [
            'If Anvatrix becomes aware of a personal-data breach affecting '
                'Customer data, it will notify the affected Customer without '
                'undue delay and, as a contractual service level under this '
                'DPA, aims to do so within 24 hours of confirming the breach. '
                'This 24-hour timeline is a contractual commitment, not a '
                'statutory deadline. Anvatrix will provide the information '
                'reasonably available to help the Customer meet its own '
                'obligations to the Data Protection Board and affected '
                'individuals.',
          ],
        ),
        LegalBlock(
          '7. Assistance & data-principal rights',
          paragraphs: [
            'Taking into account the nature of processing, Anvatrix will assist '
                'the Customer with reasonable measures to respond to requests '
                'from data principals (such as access, correction or erasure) '
                'and to meet the Customer\'s obligations under the DPDP Act.',
          ],
        ),
        LegalBlock(
          '8. Deletion & return of data',
          paragraphs: [
            'On termination of the Customer\'s account, Anvatrix will delete or '
                'de-identify Customer personal data within a reasonable period, '
                'subject to routine backups and any legal hold, and will make '
                'data available for export before deletion where the Service '
                'provides that option.',
          ],
        ),
        LegalBlock(
          '9. Acceptance & versioning',
          paragraphs: [
            'This is the current published version (v2.0). Workspace admins can '
                'review and accept the current DPA version from Settings inside '
                'the app, and Anvatrix records which version each workspace has '
                'accepted. When the DPA is updated, existing customers are asked '
                'to re-accept the new version.',
            'This public template does not include per-customer variables (such '
                'as a specific entity name or effective date). Customers who '
                'require a counter-signed DPA can request one using the contact '
                'below.',
          ],
        ),
        LegalBlock(
          '10. Contact',
          paragraphs: [
            'For questions about this DPA or to request a counter-signed copy, '
                'email admin@anvatrix.org. Anvatrix is currently completing '
                'its company registration in India; the registered entity name '
                'and address will be published here once finalised.',
          ],
        ),
        LegalBlock(
          'Annex A — Categories of personal data & nature of processing',
          paragraphs: [
            'This annex summarises the categories of Customer personal data '
                'Anvatrix processes as Data Processor, and the purpose of '
                'processing. The exact categories depend on which features a '
                'Customer enables.',
          ],
          bullets: [
            'Contact & lead data: names, phone numbers, email addresses, company '
                'details, notes, tags, stage / status and activity history of the '
                'Customer\'s leads and contacts — to operate the CRM.',
            'Employee / HR records: employee names, codes, contact details, '
                'designations, branches, attendance, leave, corrections, salary / '
                'payroll and documents — to operate the HRMS and payroll.',
            'Communications metadata & content: call logs, call recordings (where '
                'enabled) and WhatsApp / messaging metadata for connected channels '
                '— to operate the communication features.',
            'Employee attendance location: device GPS coordinates captured at each '
                'attendance punch (in / out) to verify branch presence.',
            'Employee field-movement (live location) trails: where the Customer '
                'enables the Field Movement feature and the employee gives explicit '
                'consent, precise geolocation (latitude / longitude, accuracy, '
                'speed, timestamps and distance from the branch) recorded as a '
                'breadcrumb trail for the duration of an approved, on-duty field '
                'trip — to let the Customer verify field visits. This is '
                'precise-location data, treated as sensitive; it is foreground-only '
                'and consent-gated, and the raw points are purged after the '
                'Customer\'s retention window (180 days by default). See the '
                'Privacy Policy, section 12.',
            'Account & usage data: admin / team login details, device and log data '
                'and push-notification tokens — to secure and operate the Service.',
          ],
        ),
      ],
      // ── हिंदी (Hindi) — DPDP §10.11. Toggle the "हिंदी" pill to read this. ──
      titleHi: 'डेटा प्रोसेसिंग समझौता',
      lastUpdatedHi: 'संस्करण 2.1 · 7 जुलाई 2026',
      introHi:
          'यह डेटा प्रोसेसिंग समझौता ("DPA") टेम्पलेट बताता है कि Anvatrix अपने '
          'ग्राहकों की ओर से डिजिटल पर्सनल डेटा प्रोटेक्शन अधिनियम, 2023 ("DPDP '
          'अधिनियम") के अंतर्गत व्यक्तिगत डेटा को कैसे संसाधित करता है। यह '
          'Anvatrix और सेवा का उपयोग करने वाले प्रत्येक ग्राहक ("ग्राहक") के बीच '
          'समझौते का हिस्सा है। यह पृष्ठ एक संदर्भ टेम्पलेट है; अनुरोध पर ग्राहकों '
          'को प्रति-हस्ताक्षरित प्रति उपलब्ध है।',
      blocksHi: [
        LegalBlock(
          '1. पक्षों की भूमिकाएँ',
          paragraphs: [
            'किसका डेटा शामिल है, इसके आधार पर Anvatrix दो अलग-अलग भूमिकाएँ '
                'निभाता है:',
          ],
          bullets: [
            'किसी ग्राहक द्वारा सेवा में संग्रहीत लीड, संपर्क, ग्राहक और कर्मचारी '
                'रिकॉर्ड के लिए, ग्राहक डेटा फ़िड्यूशियरी (न्यासी) है (वह तय करता '
                'है कि डेटा को क्यों और कैसे संसाधित किया जाए) और Anvatrix डेटा '
                'प्रोसेसर है, जो केवल ग्राहक के प्रलेखित निर्देशों पर कार्य करता '
                'है।',
            'ग्राहक के अपने खाताधारक डेटा (उसके एडमिन और टीम सदस्यों के नाम, कार्य '
                'ईमेल और लॉगिन विवरण) के लिए, Anvatrix डेटा फ़िड्यूशियरी (न्यासी) '
                'है।',
          ],
        ),
        LegalBlock(
          '2. दायरा और निर्देश',
          paragraphs: [
            'Anvatrix ग्राहक के व्यक्तिगत डेटा को केवल सेवा प्रदान करने और समर्थन '
                'देने के लिए संसाधित करता है, जैसा कि ग्राहक उत्पाद की सुविधाओं और '
                'सेटिंग्स के माध्यम से निर्देश देता है, और जैसा कि लागू कानून '
                'द्वारा आवश्यक हो। Anvatrix ग्राहक का व्यक्तिगत डेटा नहीं बेचता और '
                'उसे अपनी मार्केटिंग के लिए उपयोग नहीं करता।',
          ],
        ),
        LegalBlock(
          '3. मल्टी-टेनेंट पृथक्करण और सुरक्षा',
          paragraphs: [
            'प्रत्येक ग्राहक का डेटा डेटाबेस स्तर पर PostgreSQL Row-Level '
                'Security (RLS) के माध्यम से अलग रखा जाता है, ताकि एक ग्राहक दूसरे '
                'के डेटा तक न पहुँच सके। Anvatrix भेजे जाते समय और संग्रहीत होते '
                'समय एन्क्रिप्शन, भूमिका-आधारित एक्सेस नियंत्रण और '
                'न्यूनतम-विशेषाधिकार वाली डेटाबेस भूमिकाएँ लागू करता है। विवरण के '
                'लिए हमारा सुरक्षा (Security) पृष्ठ देखें।',
          ],
        ),
        LegalBlock(
          '4. सब-प्रोसेसर',
          paragraphs: [
            'Anvatrix सेवा प्रदान करने के लिए निम्नलिखित सब-प्रोसेसर का उपयोग करता '
                'है। वे उचित अनुबंधीय सुरक्षा उपायों के तहत Anvatrix की ओर से डेटा '
                'संसाधित करते हैं:',
          ],
          bullets: [
            'Neon — मैनेज्ड PostgreSQL डेटाबेस होस्टिंग। प्राथमिक डेटाबेस सिंगापुर '
                '(ap-southeast-1) में होस्ट किया गया है।',
            'Cloudflare R2 — फ़ाइल और ऑब्जेक्ट स्टोरेज (कॉल रिकॉर्डिंग, इम्पोर्ट, एक्सपोर्ट)।',
            'Google Firebase Cloud Messaging — पुश नोटिफ़िकेशन।',
            'Razorpay — भुगतान प्रोसेसिंग (भारत)।',
            'Resend — ट्रांज़ैक्शनल ईमेल डिलीवरी।',
            'Meta Platforms — जुड़े हुए चैनलों के लिए WhatsApp Business मैसेजिंग और Facebook Lead Ads।',
            'MSG91 — SMS और OTP डिलीवरी, जहाँ सक्षम हो।',
          ],
        ),
        LegalBlock(
          '5. डेटा स्थान और स्थानांतरण',
          paragraphs: [
            'जैसा कि ऊपर बताया गया है, प्राथमिक डेटाबेस वर्तमान में सिंगापुर में '
                'होस्ट किया गया है। जहाँ व्यक्तिगत डेटा भारत के बाहर संसाधित किया '
                'जाता है, वहाँ Anvatrix अपने सब-प्रोसेसर के साथ अनुबंधीय सुरक्षा '
                'उपायों पर निर्भर करता है, और DPDP अधिनियम के तहत केंद्र सरकार '
                'द्वारा सूचित सीमा-पार स्थानांतरण पर किसी भी प्रतिबंध का पालन '
                'करेगा।',
          ],
        ),
        LegalBlock(
          '6. व्यक्तिगत-डेटा उल्लंघन की सूचना',
          paragraphs: [
            'यदि Anvatrix को ग्राहक डेटा को प्रभावित करने वाले किसी '
                'व्यक्तिगत-डेटा उल्लंघन की जानकारी मिलती है, तो वह प्रभावित ग्राहक '
                'को अनुचित देरी के बिना सूचित करेगा और, इस DPA के तहत एक अनुबंधीय '
                'सेवा स्तर के रूप में, उल्लंघन की पुष्टि के 24 घंटों के भीतर ऐसा '
                'करने का लक्ष्य रखता है। यह 24-घंटे की समय-सीमा एक अनुबंधीय '
                'प्रतिबद्धता है, कोई वैधानिक समय-सीमा नहीं। Anvatrix ग्राहक को '
                'डेटा प्रोटेक्शन बोर्ड और प्रभावित व्यक्तियों के प्रति अपने '
                'दायित्वों को पूरा करने में मदद के लिए उचित रूप से उपलब्ध जानकारी '
                'प्रदान करेगा।',
          ],
        ),
        LegalBlock(
          '7. सहायता और डेटा-प्रिंसिपल अधिकार',
          paragraphs: [
            'प्रोसेसिंग की प्रकृति को ध्यान में रखते हुए, Anvatrix डेटा '
                'प्रिंसिपल्स के अनुरोधों (जैसे पहुँच, सुधार या मिटाना) का उत्तर '
                'देने और DPDP अधिनियम के तहत ग्राहक के दायित्वों को पूरा करने के '
                'लिए उचित उपायों से ग्राहक की सहायता करेगा।',
          ],
        ),
        LegalBlock(
          '8. डेटा हटाना और वापसी',
          paragraphs: [
            'ग्राहक के खाते की समाप्ति पर, Anvatrix उचित अवधि के भीतर ग्राहक के '
                'व्यक्तिगत डेटा को हटा देगा या उसकी पहचान मिटा देगा, जो नियमित '
                'बैकअप और किसी भी कानूनी रोक के अधीन है, और जहाँ सेवा वह विकल्प '
                'प्रदान करती है वहाँ हटाने से पहले डेटा को निर्यात के लिए उपलब्ध '
                'कराएगा।',
          ],
        ),
        LegalBlock(
          '9. स्वीकृति और संस्करण',
          paragraphs: [
            'यह वर्तमान प्रकाशित संस्करण (v2.0) है। वर्कस्पेस एडमिन ऐप के अंदर '
                'सेटिंग्स से वर्तमान DPA संस्करण की समीक्षा करके उसे स्वीकार कर '
                'सकते हैं, और Anvatrix यह रिकॉर्ड रखता है कि प्रत्येक वर्कस्पेस ने '
                'कौन-सा संस्करण स्वीकार किया है। जब DPA अपडेट होता है, तो मौजूदा '
                'ग्राहकों से नए संस्करण को फिर से स्वीकार करने के लिए कहा जाता है।',
            'इस सार्वजनिक टेम्पलेट में प्रति-ग्राहक चर (जैसे किसी विशिष्ट इकाई का '
                'नाम या प्रभावी तिथि) शामिल नहीं है। जिन ग्राहकों को '
                'प्रति-हस्ताक्षरित DPA चाहिए, वे नीचे दिए गए संपर्क का उपयोग करके '
                'इसका अनुरोध कर सकते हैं।',
          ],
        ),
        LegalBlock(
          '10. संपर्क',
          paragraphs: [
            'इस DPA के बारे में प्रश्नों के लिए या प्रति-हस्ताक्षरित प्रति का '
                'अनुरोध करने के लिए, admin@anvatrix.org पर ईमेल करें। Anvatrix '
                'वर्तमान में भारत में अपनी कंपनी पंजीकरण पूरी कर रहा है; पंजीकरण '
                'अंतिम होने पर पंजीकृत इकाई का नाम और पता यहाँ प्रकाशित किया '
                'जाएगा।',
          ],
        ),
        LegalBlock(
          'अनुलग्नक A — व्यक्तिगत डेटा की श्रेणियाँ और प्रोसेसिंग की प्रकृति',
          paragraphs: [
            'यह अनुलग्नक उन श्रेणियों का सारांश देता है जिनका ग्राहक का व्यक्तिगत '
                'डेटा Anvatrix डेटा प्रोसेसर के रूप में संसाधित करता है, और '
                'प्रोसेसिंग का उद्देश्य। सटीक श्रेणियाँ इस पर निर्भर करती हैं कि '
                'ग्राहक कौन-सी सुविधाएँ सक्षम करता है।',
          ],
          bullets: [
            'संपर्क और लीड डेटा: ग्राहक की लीड और संपर्कों के नाम, फ़ोन नंबर, ईमेल '
                'पते, कंपनी विवरण, नोट्स, टैग, चरण / स्थिति और गतिविधि इतिहास — CRM '
                'संचालित करने के लिए।',
            'कर्मचारी / HR रिकॉर्ड: कर्मचारी के नाम, कोड, संपर्क विवरण, पदनाम, '
                'शाखाएँ, अटेंडेंस, छुट्टी, सुधार, वेतन / पेरोल और दस्तावेज़ — HRMS '
                'और पेरोल संचालित करने के लिए।',
            'संचार मेटाडेटा और सामग्री: कॉल लॉग, कॉल रिकॉर्डिंग (जहाँ सक्षम) और '
                'जुड़े चैनलों के लिए WhatsApp / मैसेजिंग मेटाडेटा — संचार सुविधाएँ '
                'संचालित करने के लिए।',
            'कर्मचारी अटेंडेंस स्थान: शाखा-उपस्थिति सत्यापित करने के लिए हर '
                'अटेंडेंस पंच (इन / आउट) पर लिए गए डिवाइस GPS निर्देशांक।',
            'कर्मचारी फ़ील्ड-मूवमेंट (लाइव लोकेशन) ट्रेल: जहाँ ग्राहक फ़ील्ड '
                'मूवमेंट सुविधा सक्षम करता है और कर्मचारी स्पष्ट सहमति देता है, '
                'किसी स्वीकृत, ड्यूटी-पर फ़ील्ड ट्रिप की अवधि तक एक ब्रेडक्रम्ब '
                'ट्रेल के रूप में रिकॉर्ड किया गया सटीक भौगोलिक-स्थान (अक्षांश / '
                'देशांतर, सटीकता, गति, टाइमस्टैम्प और शाखा से दूरी) — ताकि ग्राहक '
                'फ़ील्ड विज़िट सत्यापित कर सके। यह सटीक-स्थान डेटा है, संवेदनशील '
                'माना जाता है; यह केवल-फ़ोरग्राउंड और सहमति-आधारित है, और कच्चे '
                '(raw) पॉइंट ग्राहक की प्रतिधारण अवधि (डिफ़ॉल्ट रूप से 180 दिन) के '
                'बाद हटा दिए जाते हैं। गोपनीयता नीति, धारा 12 देखें।',
            'खाता और उपयोग डेटा: एडमिन / टीम लॉगिन विवरण, डिवाइस और लॉग डेटा तथा '
                'पुश-नोटिफ़िकेशन टोकन — सेवा को सुरक्षित करने और संचालित करने के '
                'लिए।',
          ],
        ),
      ],
    );
  }
}
