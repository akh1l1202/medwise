import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:medwise/core/config/gemini_config_service.dart';
import 'package:medwise/core/database/bundled_db_helper.dart';
import 'package:medwise/core/database/cabinet_db_helper.dart';
import 'package:medwise/features/cabinet/data/models/cabinet_item.dart';
import 'package:medwise/features/cabinet/data/models/intake_schedule.dart';
import 'package:medwise/features/cabinet/data/repositories/cabinet_repository.dart';
import 'package:medwise/features/cabinet/domain/services/dose_depletion_service.dart';
import 'package:medwise/features/cabinet/presentation/controllers/cabinet_controller.dart';
import 'package:medwise/features/chemist_counter/data/models/chemist_cart_item.dart';
import 'package:medwise/features/chemist_counter/domain/services/salt_equivalence_service.dart';
import 'package:medwise/features/drug_interactions/data/models/drug_interaction_rule.dart';
import 'package:medwise/features/medicine_catalog/data/models/medicine_record.dart';
import 'package:medwise/features/medicine_catalog/data/repositories/medicine_catalog_repository.dart';
import 'package:medwise/features/ocr_ingestion/domain/services/gemini_vision_scanner_service.dart';
import 'package:medwise/features/profiles/data/models/family_profile.dart';
import 'package:medwise/features/profiles/data/repositories/profile_repository.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class TestCabinet implements CabinetDbHelper {
  final Database db;
  TestCabinet(this.db);
  @override Future<Database> get database async => db;
  @override Future<Database> openAt(DatabaseFactory factory,String path) => CabinetDbHelper.instance.openAt(factory,path);
  @override Future<void> close() => db.close();
}
class TestCatalog extends MedicineCatalogRepository {
  TestCatalog():super(BundledDbHelper.instance);
  @override Future<List<MedicineRecord>> searchMedicines(String query,{int limit=20}) async =>
    [const MedicineRecord(id:1,brandName:'Dolo 650 Tablet',activeSalt:'Paracetamol',strength:'650mg',dosageForm:'Tablet',packQuantity:15)];
}
void main(){
  const profile='profile-primary-self';
  final pack=CabinetItem(id:'stock',brandName:'Brand',activeSalt:'Salt',strength:'5mg',form:'Tablet',quantityRemaining:10,printedExpiry:'04/2099',profileId:profile,createdAt:DateTime(2026));
  const line=ChemistCartItem(id:'first',brandName:'Other',activeSalt:'Salt',prescribedStrength:'5mg',quantityPrescribed:10);
  test('Each unit is allocated once across lots and cart lines',(){
    const service=SaltEquivalenceService();
    final lots=[pack.copyWith(quantityRemaining:6),pack.copyWith(id:'other',quantityRemaining:4)];
    final rows=service.evaluateCart(cartItems:[line,line],cabinetItems:lots);
    expect(rows.map((r)=>r.recommendedBuyQuantity),[0,10]);
    for(final invalid in [pack.copyWith(form:'Injection'),pack.copyWith(strength:''),pack.copyWith(strength:'NA')]){
      expect(service.evaluateItem(cartItem:line,cabinetItems:[invalid]).recommendedBuyQuantity,10);
    }
  });
  test('Interaction aliases match whole words',(){
    DrugInteractionRule rule(String salt)=> DrugInteractionRule.fromJson({'salt_a':salt,'salt_b':'other'});
    expect(rule('amoxicillin').matches('Amoxycillin + Clavulanic Acid','other'),isTrue);
    expect(rule('iron').matches('Spironolactone','other'),isFalse);
  });
  test('Unverified strength and explicit SOS quantities survive prescription review',()async{
    final scanner=GeminiVisionScannerService(TestCatalog(),GeminiConfigService());
    final result=await scanner.parseGeminiJsonResponse(jsonEncode({'items':[
      {'brandName':'Dolo 650 Tablet','potency':'500mg','frequency':'101','days':7},
      {'brandName':'Dolo 650 Tablet','potency':'650mg','frequency':'SOS','totalUnitsPrescribed':3},
    ]}),mode:VisionScanMode.prescription);
    expect(result.items.first.matchedRecord.strength,'500mg');
    expect(result.items.first.isCatalogVerified,isFalse);
    expect(result.items.first.isSelected,isFalse);
    expect(result.items.first.quantity,14);
    expect(result.items.last.quantity,3);
    final conflictPkg=await scanner.parseGeminiJsonResponse(jsonEncode({'items':[
      {'brandName':'Dolo 650 Tablet','potency':'500mg'},
    ]}),mode:VisionScanMode.packaging);
    expect(conflictPkg.items.first.isCatalogVerified,isFalse);
    expect(conflictPkg.items.first.verificationWarning,contains('Strength conflict'));
    final validPkg=await scanner.parseGeminiJsonResponse(jsonEncode({'items':[
      {'brandName':'Dolo 650 Tablet','potency':'650mg','expiryDate':'04/2028'},
    ]}),mode:VisionScanMode.packaging);
    expect(validPkg.items.first.isCatalogVerified,isTrue);
    expect(validPkg.items.first.matchedRecord.id,1);
  });

  group('Production SQLite schema',(){
    late TestCabinet helper;
    late CabinetRepository repo;
    const slot=IntakeSchedule(id:'slot',profileId:profile,cabinetItemId:'stock',timeOfDay:'08:00',doseAmount:2);
    setUp(()async{
      sqfliteFfiInit();
      helper=TestCabinet(await CabinetDbHelper.instance.openAt(databaseFactoryFfi,inMemoryDatabasePath));
      repo=CabinetRepository(helper);
      await repo.addCabinetItem(pack);
      await repo.addSchedule(slot);
    });
    tearDown(() => helper.close());
    test('Concurrent taps record exactly one dose and profile edit preserves history',()async{
      final service=DoseDepletionService(repo);
      final results=await Future.wait(List.generate(3,(_)=>service.markDoseTaken(schedule:slot,item:pack,now:DateTime(2026,12,10))));
      expect(results.where((r)=>!r.wasBlocked).length,1);
      await ProfileRepository(helper).saveProfile(const FamilyProfile(id:profile,name:'Updated',relation:'Self',allergies:[],isPrimary:true));
      expect((await repo.getCabinetItemById(pack.id))?.quantityRemaining,8);
      expect(await repo.getSchedule(slot.id),isNotNull);
      expect((await repo.getDoseLogsForDate('2026-12-10')).length,1);
    });
    test('Stock failure rolls back the log, expired and partial doses do not consume a slot',()async{
      final service=DoseDepletionService(repo);
      Future<DoseDepletionResult> take()=>service.markDoseTaken(schedule:slot,item:pack,now:DateTime(2026,12,10));
      await helper.db.execute("CREATE TRIGGER reject_stock BEFORE UPDATE ON cabinet_items BEGIN SELECT RAISE(ABORT,'fixture'); END");
      await expectLater(take(),throwsA(isA<DatabaseException>()));
      await helper.db.execute('DROP TRIGGER reject_stock');
      for(final invalid in [pack.copyWith(printedExpiry:'01/2000'),pack.copyWith(quantityRemaining:1)]){
        await repo.updateCabinetItem(invalid);
        expect((await take()).wasBlocked,isTrue);
      }
      expect(await repo.getDoseLogsForDate('2026-12-10'),isEmpty);
    });
    test('Later expiry creates a separate lot and a failed purchase batch rolls back',()async{
      final container=ProviderContainer(overrides:[cabinetRepositoryProvider.overrideWithValue(repo)]);
      addTearDown(container.dispose);
      await container.read(cabinetNotifierProvider.future);
      final cabinet=container.read(cabinetNotifierProvider.notifier);
      await cabinet.topUpExistingItem(existingItem:pack,additionalQuantity:4,enteredExpiryRaw:'05/2099');
      expect((await repo.getCabinetItemById(pack.id))!.quantityRemaining,10);
      expect((await repo.getCabinetItemById(pack.id))!.printedExpiry,'04/2099');
      expect((await repo.getCabinetItems()).singleWhere((i)=>i.id!=pack.id).quantityRemaining,4);
      await expectLater(cabinet.addItems([pack.copyWith(id:'new'),pack]),throwsA(isA<DatabaseException>()));
      expect(await repo.getCabinetItemById('new'),isNull);
    });
  });
}
