import 'package:flutter/material.dart';

import 'legal_scaffold.dart';

/// Public Terms of Service at `/terms`. Starter copy tailored to Anvatrix. Have
/// it reviewed by a legal professional, and publish the registered entity
/// name/address once company registration is finalised.
class TermsPage extends StatelessWidget {
  const TermsPage({super.key});

  @override
  Widget build(BuildContext context) {
    return const LegalScaffold(
      title: 'Terms of Service',
      lastUpdated: '29 May 2026',
      intro:
          'These Terms of Service ("Terms") are a legal agreement between you '
          'and Anvatrix and govern your access to and use of the Anvatrix '
          'CRM + HRMS platform, websites and related services (the "Service"). '
          'By creating an account or using the Service, you agree to these '
          'Terms. If you use the Service on behalf of an organisation, you '
          'confirm that you are authorised to bind that organisation to these '
          'Terms.',
      blocks: [
        LegalBlock(
          '1. Eligibility & accounts',
          bullets: [
            'You must be at least 18 years old and use the Service for business '
                'purposes.',
            'You agree to provide accurate information and keep it up to date.',
            'You are responsible for your login credentials and for all '
                'activity under your account.',
            'Notify us immediately at admin@anvatrix.org if you suspect any '
                'unauthorised use of your account.',
          ],
        ),
        LegalBlock(
          '2. The Service',
          paragraphs: [
            'Anvatrix provides cloud-based CRM and HRMS tools, including lead '
                'and contact management, sales pipelines, AI lead scoring, HR '
                'records, communications and automations. We may add, change or '
                'remove features over time. The Service is offered on a '
                'subscription basis.',
          ],
        ),
        LegalBlock(
          '3. Subscriptions, billing & taxes',
          bullets: [
            'Fees depend on the plan you choose and are billed in advance for '
                'each billing cycle.',
            'Payments are processed by Razorpay; applicable taxes, including '
                'GST, are charged in addition to the listed fees.',
            'Subscriptions renew automatically unless cancelled before the '
                'renewal date.',
            'Pricing shown at launch is indicative and may change with prior '
                'notice.',
            'Refunds, if any, are handled in line with our then-current refund '
                'practices and applicable law.',
          ],
        ),
        LegalBlock(
          '4. Your data & content',
          paragraphs: [
            'You retain all rights to the data you submit to the Service '
                '("Customer Data"). You grant Anvatrix a limited licence to '
                'host, process, transmit and display Customer Data solely to '
                'provide and improve the Service.',
            'You are responsible for the lawfulness of your Customer Data and '
                'for obtaining any consents required from your contacts and '
                'employees — including for calls, WhatsApp and marketing '
                'communications — and for complying with applicable laws such '
                'as TRAI / DND regulations and the Digital Personal Data '
                'Protection Act, 2023.',
          ],
        ),
        LegalBlock(
          '5. Acceptable use',
          paragraphs: ['You agree not to:'],
          bullets: [
            'use the Service for any unlawful, infringing or harmful purpose;',
            'send spam or any communications that violate applicable laws or '
                'consent requirements;',
            'attempt to breach security, probe, reverse engineer or disrupt '
                'the Service;',
            'upload malware or harmful code;',
            'use the Service to build a competing product or to resell it '
                'without our permission.',
          ],
        ),
        LegalBlock(
          '6. Intellectual property',
          paragraphs: [
            'Anvatrix and its licensors own all rights in the platform, '
                'software, design and trademarks. We grant you a limited, '
                'non-exclusive, non-transferable right to use the Service '
                'during your subscription. These Terms do not transfer any of '
                'our intellectual property to you.',
          ],
        ),
        LegalBlock(
          '7. Service availability',
          paragraphs: [
            'We work to keep the Service available and reliable, but it is '
                'provided on an "as is" and "as available" basis. During early '
                'access or beta phases, features may change or be interrupted, '
                'and we may carry out scheduled or emergency maintenance.',
          ],
        ),
        LegalBlock(
          '8. Suspension & termination',
          paragraphs: [
            'You may cancel your subscription at any time. We may suspend or '
                'terminate your access if you breach these Terms, fail to pay, '
                'or where required for legal or security reasons. On '
                'termination, your right to use the Service ends; we may delete '
                'Customer Data after a reasonable retention window, so please '
                'export anything you need beforehand.',
          ],
        ),
        LegalBlock(
          '9. Disclaimers',
          paragraphs: [
            'To the extent permitted by law, we disclaim all implied '
                'warranties, including merchantability, fitness for a '
                'particular purpose and non-infringement. AI-generated outputs '
                '(such as lead scores and suggestions) are provided for '
                'guidance only and are not guaranteed to be accurate.',
          ],
        ),
        LegalBlock(
          '10. Limitation of liability',
          paragraphs: [
            'To the maximum extent permitted by law, Anvatrix\'s total '
                'liability arising out of or related to the Service is limited '
                'to the fees you paid in the twelve months before the event '
                'giving rise to the claim. We are not liable for indirect, '
                'incidental, special or consequential damages, or for lost '
                'profits, revenue or data.',
          ],
        ),
        LegalBlock(
          '11. Indemnity',
          paragraphs: [
            'You agree to indemnify and hold Anvatrix harmless from claims, '
                'losses and expenses arising out of your Customer Data or your '
                'breach of these Terms or applicable law.',
          ],
        ),
        LegalBlock(
          '12. Governing law & disputes',
          paragraphs: [
            'These Terms are governed by the laws of India. You agree that the '
                'courts of competent jurisdiction in India will have exclusive '
                'jurisdiction over any disputes arising from these Terms or the '
                'Service.',
          ],
        ),
        LegalBlock(
          '13. Changes to these Terms',
          paragraphs: [
            'We may update these Terms from time to time. If we make material '
                'changes, we will notify you through the Service or by email. '
                'Your continued use of the Service after an update means you '
                'accept the revised Terms.',
          ],
        ),
        LegalBlock(
          '14. Contact',
          paragraphs: [
            'Questions about these Terms? Email admin@anvatrix.org. '
                'Anvatrix is currently completing its company registration in '
                'India; the registered entity name and address will be '
                'published here once registration is finalised.',
          ],
        ),
      ],
      // ── हिंदी (Hindi) — DPDP §10.11. Toggle the "हिंदी" pill to read this. ──
      titleHi: 'सेवा की शर्तें',
      lastUpdatedHi: '29 मई 2026',
      introHi:
          'ये सेवा की शर्तें ("शर्तें") आपके और Anvatrix के बीच एक कानूनी समझौता '
          'हैं और Anvatrix CRM + HRMS प्लेटफ़ॉर्म, वेबसाइटों और संबंधित सेवाओं '
          '("सेवा") तक आपकी पहुँच और उपयोग को नियंत्रित करती हैं। खाता बनाकर या '
          'सेवा का उपयोग करके, आप इन शर्तों से सहमत होते हैं। यदि आप किसी संगठन '
          'की ओर से सेवा का उपयोग करते हैं, तो आप पुष्टि करते हैं कि आप उस संगठन '
          'को इन शर्तों से बाध्य करने के लिए अधिकृत हैं।',
      blocksHi: [
        LegalBlock(
          '1. पात्रता और खाते',
          bullets: [
            'आपकी आयु कम से कम 18 वर्ष होनी चाहिए और आपको सेवा का उपयोग '
                'व्यावसायिक उद्देश्यों के लिए करना चाहिए।',
            'आप सटीक जानकारी प्रदान करने और उसे अद्यतन रखने के लिए सहमत हैं।',
            'आप अपने लॉगिन क्रेडेंशियल और अपने खाते के अंतर्गत होने वाली सभी '
                'गतिविधियों के लिए ज़िम्मेदार हैं।',
            'यदि आपको अपने खाते के किसी अनधिकृत उपयोग का संदेह हो, तो तुरंत '
                'admin@anvatrix.org पर हमें सूचित करें।',
          ],
        ),
        LegalBlock(
          '2. सेवा',
          paragraphs: [
            'Anvatrix क्लाउड-आधारित CRM और HRMS उपकरण प्रदान करता है, जिनमें लीड '
                'और संपर्क प्रबंधन, सेल्स पाइपलाइन, AI लीड स्कोरिंग, HR रिकॉर्ड, '
                'संचार और ऑटोमेशन शामिल हैं। हम समय के साथ सुविधाएँ जोड़, बदल या '
                'हटा सकते हैं। सेवा सदस्यता (subscription) के आधार पर प्रदान की '
                'जाती है।',
          ],
        ),
        LegalBlock(
          '3. सदस्यता, बिलिंग और कर',
          bullets: [
            'शुल्क आपके द्वारा चुनी गई योजना पर निर्भर करता है और प्रत्येक बिलिंग '
                'चक्र के लिए अग्रिम रूप से लिया जाता है।',
            'भुगतान Razorpay द्वारा संसाधित किए जाते हैं; लागू कर, जिनमें GST '
                'शामिल है, सूचीबद्ध शुल्क के अतिरिक्त लिए जाते हैं।',
            'नवीनीकरण की तारीख से पहले रद्द न किए जाने तक सदस्यता स्वचालित रूप से '
                'नवीनीकृत हो जाती है।',
            'लॉन्च के समय दिखाई गई कीमतें सांकेतिक हैं और पूर्व सूचना के साथ बदल '
                'सकती हैं।',
            'रिफ़ंड, यदि कोई हो, हमारी तत्कालीन रिफ़ंड प्रथाओं और लागू कानून के '
                'अनुसार संभाले जाते हैं।',
          ],
        ),
        LegalBlock(
          '4. आपका डेटा और सामग्री',
          paragraphs: [
            'आप सेवा में सबमिट किए गए डेटा ("ग्राहक डेटा") पर सभी अधिकार बनाए '
                'रखते हैं। आप Anvatrix को केवल सेवा प्रदान करने और बेहतर बनाने के '
                'उद्देश्य से ग्राहक डेटा को होस्ट, संसाधित, संचारित और प्रदर्शित '
                'करने का सीमित लाइसेंस देते हैं।',
            'आप अपने ग्राहक डेटा की वैधता के लिए और अपने संपर्कों तथा कर्मचारियों '
                'से आवश्यक सहमति प्राप्त करने के लिए ज़िम्मेदार हैं — जिसमें कॉल, '
                'WhatsApp और मार्केटिंग संचार शामिल हैं — और TRAI / DND नियमों '
                'तथा डिजिटल पर्सनल डेटा प्रोटेक्शन अधिनियम, 2023 जैसे लागू '
                'कानूनों का पालन करने के लिए भी।',
          ],
        ),
        LegalBlock(
          '5. स्वीकार्य उपयोग',
          paragraphs: ['आप सहमत हैं कि आप निम्नलिखित नहीं करेंगे:'],
          bullets: [
            'सेवा का उपयोग किसी भी गैरकानूनी, उल्लंघनकारी या हानिकारक उद्देश्य के '
                'लिए करना;',
            'स्पैम या ऐसा कोई संचार भेजना जो लागू कानूनों या सहमति आवश्यकताओं का '
                'उल्लंघन करता हो;',
            'सुरक्षा भंग करने, जाँच करने, रिवर्स इंजीनियर करने या सेवा को बाधित '
                'करने का प्रयास करना;',
            'मैलवेयर या हानिकारक कोड अपलोड करना;',
            'हमारी अनुमति के बिना सेवा का उपयोग प्रतिस्पर्धी उत्पाद बनाने या उसे '
                'पुनः बेचने के लिए करना।',
          ],
        ),
        LegalBlock(
          '6. बौद्धिक संपदा',
          paragraphs: [
            'Anvatrix और उसके लाइसेंसकर्ता प्लेटफ़ॉर्म, सॉफ़्टवेयर, डिज़ाइन और '
                'ट्रेडमार्क के सभी अधिकारों के स्वामी हैं। हम आपको आपकी सदस्यता '
                'के दौरान सेवा का उपयोग करने का एक सीमित, गैर-अनन्य, '
                'गैर-हस्तांतरणीय अधिकार देते हैं। ये शर्तें हमारी कोई भी बौद्धिक '
                'संपदा आपको हस्तांतरित नहीं करतीं।',
          ],
        ),
        LegalBlock(
          '7. सेवा की उपलब्धता',
          paragraphs: [
            'हम सेवा को उपलब्ध और विश्वसनीय बनाए रखने का प्रयास करते हैं, लेकिन यह '
                '"जैसी है" और "जैसी उपलब्ध है" के आधार पर प्रदान की जाती है। '
                'प्रारंभिक एक्सेस या बीटा चरणों के दौरान, सुविधाएँ बदल सकती हैं या '
                'बाधित हो सकती हैं, और हम निर्धारित या आपातकालीन रखरखाव कर सकते '
                'हैं।',
          ],
        ),
        LegalBlock(
          '8. निलंबन और समाप्ति',
          paragraphs: [
            'आप किसी भी समय अपनी सदस्यता रद्द कर सकते हैं। यदि आप इन शर्तों का '
                'उल्लंघन करते हैं, भुगतान करने में विफल रहते हैं, या जहाँ कानूनी '
                'या सुरक्षा कारणों से आवश्यक हो, तो हम आपकी पहुँच को निलंबित या '
                'समाप्त कर सकते हैं। समाप्ति पर, सेवा का उपयोग करने का आपका अधिकार '
                'समाप्त हो जाता है; हम एक उचित प्रतिधारण अवधि के बाद ग्राहक डेटा '
                'हटा सकते हैं, इसलिए कृपया जो भी आवश्यक हो उसे पहले से निर्यात '
                '(export) कर लें।',
          ],
        ),
        LegalBlock(
          '9. अस्वीकरण (Disclaimers)',
          paragraphs: [
            'कानून द्वारा अनुमत सीमा तक, हम सभी निहित वारंटियों को अस्वीकार करते '
                'हैं, जिनमें व्यापारिकता, किसी विशेष उद्देश्य के लिए उपयुक्तता और '
                'गैर-उल्लंघन शामिल हैं। AI द्वारा उत्पन्न परिणाम (जैसे लीड स्कोर '
                'और सुझाव) केवल मार्गदर्शन के लिए दिए जाते हैं और उनके सटीक होने '
                'की गारंटी नहीं है।',
          ],
        ),
        LegalBlock(
          '10. दायित्व की सीमा',
          paragraphs: [
            'कानून द्वारा अनुमत अधिकतम सीमा तक, सेवा से उत्पन्न या उससे संबंधित '
                'Anvatrix का कुल दायित्व दावे को जन्म देने वाली घटना से पहले के '
                'बारह महीनों में आपके द्वारा भुगतान किए गए शुल्क तक सीमित है। हम '
                'अप्रत्यक्ष, आकस्मिक, विशेष या परिणामी क्षति, या खोए हुए लाभ, '
                'राजस्व या डेटा के लिए ज़िम्मेदार नहीं हैं।',
          ],
        ),
        LegalBlock(
          '11. क्षतिपूर्ति (Indemnity)',
          paragraphs: [
            'आप सहमत हैं कि आप अपने ग्राहक डेटा या इन शर्तों अथवा लागू कानून के '
                'आपके उल्लंघन से उत्पन्न दावों, हानियों और खर्चों से Anvatrix की '
                'क्षतिपूर्ति करेंगे और उसे सुरक्षित रखेंगे।',
          ],
        ),
        LegalBlock(
          '12. शासी कानून और विवाद',
          paragraphs: [
            'ये शर्तें भारत के कानूनों द्वारा शासित हैं। आप सहमत हैं कि इन शर्तों '
                'या सेवा से उत्पन्न किसी भी विवाद पर भारत में सक्षम अधिकार-क्षेत्र '
                'वाली अदालतों का अनन्य अधिकार-क्षेत्र होगा।',
          ],
        ),
        LegalBlock(
          '13. इन शर्तों में बदलाव',
          paragraphs: [
            'हम समय-समय पर इन शर्तों को अपडेट कर सकते हैं। यदि हम महत्वपूर्ण बदलाव '
                'करते हैं, तो हम आपको सेवा के माध्यम से या ईमेल द्वारा सूचित '
                'करेंगे। अपडेट के बाद सेवा का उपयोग जारी रखने का अर्थ है कि आप '
                'संशोधित शर्तों को स्वीकार करते हैं।',
          ],
        ),
        LegalBlock(
          '14. संपर्क',
          paragraphs: [
            'इन शर्तों के बारे में प्रश्न? admin@anvatrix.org पर ईमेल करें। '
                'Anvatrix वर्तमान में भारत में अपनी कंपनी पंजीकरण पूरी कर रहा है; '
                'पंजीकरण अंतिम होने पर पंजीकृत इकाई का नाम और पता यहाँ प्रकाशित '
                'किया जाएगा।',
          ],
        ),
      ],
    );
  }
}
