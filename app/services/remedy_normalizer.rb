class RemedyNormalizer
  ABBREVIATIONS = {
    "Nux Vom." => "Nux Vomica",
    "Nux Vom" => "Nux Vomica",
    "Arn. Mont." => "Arnica Montana",
    "Arn. Mont" => "Arnica Montana",
    "Arn." => "Arnica Montana",
    "Bell." => "Belladonna",
    "Bell" => "Belladonna",
    "Puls." => "Pulsatilla",
    "Puls" => "Pulsatilla",
    "Ign." => "Ignatia Amara",
    "Ign" => "Ignatia Amara",
    "Lyc." => "Lycopodium",
    "Lyc" => "Lycopodium",
    "Sulph." => "Sulphur",
    "Sulph" => "Sulphur",
    "Calc. Carb." => "Calcarea Carbonica",
    "Calc Carb" => "Calcarea Carbonica",
    "Sep." => "Sepia",
    "Nat. Mur." => "Natrum Muriaticum",
    "Nat Mur" => "Natrum Muriaticum",
    "Phos." => "Phosphorus",
    "Phos" => "Phosphorus",
    "Bry." => "Bryonia",
    "Bry" => "Bryonia",
    "Acon." => "Aconitum Napellus",
    "Acon" => "Aconitum Napellus",
    "Apis Mel." => "Apis Mellifica",
    "Apis Mel" => "Apis Mellifica",
    "Rhus Tox." => "Rhus Toxicodendron",
    "Rhus Tox" => "Rhus Toxicodendron"
  }.freeze

  def self.normalize(name)
    return nil if name.blank?
    normalized = name.strip
    ABBREVIATIONS.each do |abbrev, full|
      if normalized.casecmp(abbrev).zero?
        normalized = full
        break
      end
    end
    normalized.split(/\s+/).map(&:capitalize).join(" ")
  end
end
