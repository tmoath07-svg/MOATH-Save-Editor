import Foundation
struct FeatureOptions { var refillAmmo=false; var addMissingAmmo=false; var statsMax=false; var completionMax=false; var garageFreeRepair=false; var wardrobeArmourFull=false; var worldHealthFull=false; var worldHour: Int?=nil; var anyEnabled: Bool { false } }
struct FeatureState { var ammoSummary:[String]=[]; var statsSummary:[String]=[]; var completionPercent:Double?=nil; var vehicleCount=0; var repairTotal:Int64=0; var wardrobeCount=0; var health:Double?=nil; var armour:Double?=nil; var armourMax:Double?=nil; var clockHour:Int?=nil; var clockMinute:Int?=nil }
enum FeatureEditor { static func scan(jsav: Data) -> FeatureState { FeatureState() }; static func apply(jsav: Data, options: FeatureOptions) throws -> Data { jsav } }
