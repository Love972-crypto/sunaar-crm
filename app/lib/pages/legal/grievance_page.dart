import 'package:flutter/material.dart';

import 'legal_scaffold.dart';

/// Public Grievance Redressal page at `/grievance` (DPDP Act §10.11). Publishes
/// the Grievance Officer contact and how complaints are handled. The address is
/// rendered as a tappable mailto via [LegalScaffold.contactEmail].
class GrievancePage extends StatelessWidget {
  const GrievancePage({super.key});

  @override
  Widget build(BuildContext context) {
    return const LegalScaffold(
      title: 'Grievance Redressal',
      lastUpdated: '5 June 2026',
      contactEmail: 'admin@anvatrix.org',
      intro:
          'Anvatrix handles your privacy concerns and complaints promptly and '
          'fairly, as required by the Digital Personal Data Protection Act, '
          '2023. This page explains who to contact and what to expect.',
      blocks: [
        LegalBlock(
          '1. Grievance Officer',
          paragraphs: [
            'The Anvatrix Grievance Officer is Vipin Panchal (Founder), '
                'reachable at admin@anvatrix.org. The officer is '
                'responsible for addressing questions and complaints about how '
                'your personal data is handled, and we aim to respond within '
                '72 hours.',
          ],
        ),
        LegalBlock(
          '2. How to raise a grievance',
          paragraphs: [
            'Email admin@anvatrix.org with a description of your concern '
                'and, where relevant, the workspace or account involved. Please '
                'include enough detail for us to identify the issue and respond.',
          ],
          bullets: [
            'If your data is held in Anvatrix by one of our customers (for '
                'example because you are their lead or employee), that customer '
                'is the Data Fiduciary — we will guide your request to them '
                'where appropriate.',
            'For your own Anvatrix account-holder data, Anvatrix is the Data '
                'Fiduciary and will handle your request directly.',
          ],
        ),
        LegalBlock(
          '3. Our response',
          paragraphs: [
            'We aim to acknowledge every grievance promptly and to resolve it '
                'within the timelines expected under the DPDP Act. If you are '
                'not satisfied with our response, you may escalate to the Data '
                'Protection Board of India once it is operational.',
          ],
        ),
      ],
      // ── हिंदी (Hindi) — DPDP §10.11. Toggle the "हिंदी" pill to read this. ──
      titleHi: 'शिकायत निवारण',
      lastUpdatedHi: '5 जून 2026',
      introHi:
          'Anvatrix आपकी गोपनीयता संबंधी चिंताओं और शिकायतों को तुरंत और '
          'निष्पक्ष रूप से संभालता है, जैसा कि डिजिटल पर्सनल डेटा प्रोटेक्शन '
          'अधिनियम, 2023 द्वारा आवश्यक है। यह पृष्ठ बताता है कि किससे संपर्क करना '
          'है और क्या अपेक्षा करनी है।',
      blocksHi: [
        LegalBlock(
          '1. शिकायत अधिकारी',
          paragraphs: [
            'Anvatrix के शिकायत अधिकारी विपिन पांचाल (संस्थापक) हैं, जिन्हें '
                'admin@anvatrix.org पर संपर्क किया जा सकता है। अधिकारी आपके '
                'व्यक्तिगत डेटा को कैसे संभाला जाता है, इस बारे में प्रश्नों और '
                'शिकायतों का समाधान करने के लिए ज़िम्मेदार हैं, और हम 72 घंटों के '
                'भीतर उत्तर देने का लक्ष्य रखते हैं।',
          ],
        ),
        LegalBlock(
          '2. शिकायत कैसे दर्ज करें',
          paragraphs: [
            'admin@anvatrix.org पर अपनी चिंता का विवरण और, जहाँ प्रासंगिक हो, '
                'संबंधित वर्कस्पेस या खाता बताते हुए ईमेल करें। कृपया इतना विवरण '
                'शामिल करें कि हम समस्या की पहचान कर सकें और उत्तर दे सकें।',
          ],
          bullets: [
            'यदि आपका डेटा Anvatrix में हमारे किसी ग्राहक द्वारा रखा गया है '
                '(उदाहरण के लिए क्योंकि आप उनकी लीड या कर्मचारी हैं), तो वह ग्राहक '
                'डेटा फ़िड्यूशियरी (न्यासी) है — जहाँ उपयुक्त हो, हम आपके अनुरोध '
                'को उन तक पहुँचाने में मार्गदर्शन करेंगे।',
            'आपके अपने Anvatrix खाताधारक डेटा के लिए, Anvatrix डेटा फ़िड्यूशियरी '
                '(न्यासी) है और आपके अनुरोध को सीधे संभालेगा।',
          ],
        ),
        LegalBlock(
          '3. हमारी प्रतिक्रिया',
          paragraphs: [
            'हम प्रत्येक शिकायत को तुरंत स्वीकार करने और DPDP अधिनियम के तहत '
                'अपेक्षित समय-सीमा के भीतर उसका समाधान करने का लक्ष्य रखते हैं। '
                'यदि आप हमारी प्रतिक्रिया से संतुष्ट नहीं हैं, तो आप भारत के डेटा '
                'प्रोटेक्शन बोर्ड के चालू होने पर उसके पास मामला उठा सकते हैं।',
          ],
        ),
      ],
    );
  }
}
