class RemedyNormalizer
  # Common abbreviations and spelling variants → canonical names
  ABBREVIATIONS = {
    # Standard abbreviations
    "Acon." => "Aconitum Napellus", "Acon" => "Aconitum Napellus", "Aconite" => "Aconitum Napellus",
    "Aeth." => "Aethusa Cynapium",
    "Agar." => "Agaricus Muscarius",
    "All-c." => "Allium Cepa", "Allium Cepa" => "Allium Cepa",
    "Alum." => "Alumina",
    "Ambr." => "Ambra Grisea",
    "Am-c." => "Ammonium Carbonicum", "Ammon. Carb." => "Ammonium Carbonicum",
    "Am-m." => "Ammonium Muriaticum",
    "Anac." => "Anacardium Orientale",
    "Ant-c." => "Antimonium Crudum", "Ant. Crud." => "Antimonium Crudum",
    "Ant-t." => "Antimonium Tartaricum", "Ant. Tart." => "Antimonium Tartaricum",
    "Apis" => "Apis Mellifica", "Apis Mel." => "Apis Mellifica", "Apis Mel" => "Apis Mellifica",
    "Arg-n." => "Argentum Nitricum", "Arg. Nit." => "Argentum Nitricum", "Arg Nit" => "Argentum Nitricum",
    "Arg-m." => "Argentum Metallicum",
    "Arn." => "Arnica Montana", "Arn. Mont." => "Arnica Montana", "Arn. Mont" => "Arnica Montana", "Arnica" => "Arnica Montana",
    "Ars." => "Arsenicum Album", "Ars. Alb." => "Arsenicum Album", "Ars Alb" => "Arsenicum Album", "Arsenicum" => "Arsenicum Album",
    "Aur." => "Aurum Metallicum", "Aur-m." => "Aurum Metallicum",
    "Bapt." => "Baptisia Tinctoria",
    "Bar-c." => "Baryta Carbonica", "Baryta Carb." => "Baryta Carbonica",
    "Bell." => "Belladonna", "Bell" => "Belladonna", "Belladona" => "Belladonna",
    "Berb." => "Berberis Vulgaris", "Berberis" => "Berberis Vulgaris",
    "Bor." => "Borax",
    "Bov." => "Bovista",
    "Brom." => "Bromium",
    "Bry." => "Bryonia", "Bry" => "Bryonia",
    "Cact." => "Cactus Grandiflorus",
    "Calc." => "Calcarea Carbonica", "Calc. Carb." => "Calcarea Carbonica", "Calc Carb" => "Calcarea Carbonica", "Calcarea" => "Calcarea Carbonica",
    "Calc-f." => "Calcarea Fluorica", "Calc. Fluor." => "Calcarea Fluorica",
    "Calc-p." => "Calcarea Phosphorica", "Calc. Phos." => "Calcarea Phosphorica",
    "Calc-s." => "Calcarea Sulphurica",
    "Calend." => "Calendula Officinalis", "Calendula" => "Calendula Officinalis",
    "Camph." => "Camphora",
    "Canth." => "Cantharis",
    "Caps." => "Capsicum Annuum",
    "Carb-v." => "Carbo Vegetabilis", "Carbo Veg." => "Carbo Vegetabilis",
    "Caust." => "Causticum",
    "Cham." => "Chamomilla", "Chamomilla Vulgaris" => "Chamomilla",
    "Chel." => "Chelidonium Majus", "Chelidonium" => "Chelidonium Majus",
    "China" => "China Rubra", "Chin." => "China Rubra", "China Officinalis" => "China Rubra",
    "Cic." => "Cicuta Virosa",
    "Cimic." => "Cimicifuga Racemosa", "Cimicifuga" => "Cimicifuga Racemosa",
    "Cocc." => "Cocculus Indicus", "Cocculus" => "Cocculus Indicus",
    "Coff." => "Coffea Cruda", "Coffea" => "Coffea Cruda",
    "Colch." => "Colchicum Autumnale",
    "Coloc." => "Colocynthis",
    "Con." => "Conium Maculatum", "Conium" => "Conium Maculatum",
    "Crot-h." => "Crotalus Horridus",
    "Cupr." => "Cuprum Metallicum", "Cuprum" => "Cuprum Metallicum",
    "Dig." => "Digitalis Purpurea", "Digitalis" => "Digitalis Purpurea",
    "Dros." => "Drosera Rotundifolia", "Drosera" => "Drosera Rotundifolia",
    "Dulc." => "Dulcamara",
    "Euphr." => "Euphrasia Officinalis", "Euphrasia" => "Euphrasia Officinalis",
    "Eup-per." => "Eupatorium Perfoliatum",
    "Ferr." => "Ferrum Metallicum", "Ferrum" => "Ferrum Metallicum",
    "Ferr-p." => "Ferrum Phosphoricum",
    "Gels." => "Gelsemium Sempervirens", "Gelsemium" => "Gelsemium Sempervirens",
    "Glon." => "Glonoinum",
    "Graph." => "Graphites",
    "Ham." => "Hamamelis Virginiana", "Hamamelis" => "Hamamelis Virginiana",
    "Hep." => "Hepar Sulphuris Calcareum", "Hep. Sulf." => "Hepar Sulphuris Calcareum",
    "Hepar Sulphur" => "Hepar Sulphuris Calcareum", "Hepar Sulfur" => "Hepar Sulphuris Calcareum",
    "HcPA. Sulfur" => "Hepar Sulphuris Calcareum",
    "Hydr." => "Hydrastis Canadensis", "Hydrastis" => "Hydrastis Canadensis",
    "Hyos." => "Hyoscyamus Niger",
    "Hyper." => "Hypericum Perforatum", "Hypericum" => "Hypericum Perforatum",
    "Ign." => "Ignatia Amara", "Ign" => "Ignatia Amara", "Ignatia" => "Ignatia Amara",
    "Iod." => "Iodum",
    "Ip." => "Ipecacuanha", "Ipeca" => "Ipecacuanha",
    "Iris" => "Iris Versicolor",
    "Kali-bi." => "Kalium Bichromicum", "Kali Bich." => "Kalium Bichromicum", "Kali Bich" => "Kalium Bichromicum",
    "Kali-c." => "Kalium Carbonicum", "Kali Carb." => "Kalium Carbonicum",
    "Kali-m." => "Kalium Muriaticum", "Kali Mur." => "Kalium Muriaticum",
    "Kali-p." => "Kalium Phosphoricum", "Kali Phos." => "Kalium Phosphoricum",
    "Kali-s." => "Kalium Sulphuricum",
    "Kreos." => "Kreosotum",
    "Lach." => "Lachesis Mutus", "Lachesis" => "Lachesis Mutus",
    "Led." => "Ledum Palustre", "Ledum" => "Ledum Palustre",
    "Lil-t." => "Lilium Tigrinum",
    "Lyc." => "Lycopodium Clavatum", "Lyc" => "Lycopodium Clavatum", "Lycopodium" => "Lycopodium Clavatum",
    "Mag-c." => "Magnesia Carbonica",
    "Mag-m." => "Magnesia Muriatica",
    "Mag-p." => "Magnesia Phosphorica",
    "Merc." => "Mercurius Solubilis", "Merc. Sol." => "Mercurius Solubilis", "Merc Sol" => "Mercurius Solubilis", "Mercurius" => "Mercurius Solubilis",
    "Merc-c." => "Mercurius Corrosivus",
    "Merc-i-f." => "Mercurius Iodatus Flavus",
    "Merc-i-r." => "Mercurius Iodatus Ruber",
    "Mez." => "Mezereum",
    "Nat-c." => "Natrum Carbonicum",
    "Nat-m." => "Natrum Muriaticum", "Nat. Mur." => "Natrum Muriaticum", "Nat Mur" => "Natrum Muriaticum", "Natrium Muriaticum" => "Natrum Muriaticum",
    "Nat-p." => "Natrum Phosphoricum",
    "Nat-s." => "Natrum Sulphuricum",
    "Nit-ac." => "Nitricum Acidum", "Nitric Acid" => "Nitricum Acidum",
    "Nux-m." => "Nux Moschata",
    "Nux-v." => "Nux Vomica", "Nux Vom." => "Nux Vomica", "Nux Vom" => "Nux Vomica",
    # Telegram autocorrect victims (iOS / Italian keyboard turns "Nux" into "Mix"/"Mux")
    "Mix" => "Nux Vomica", "Mix Vomica" => "Nux Vomica",
    "Mux" => "Nux Vomica", "Mux Vomica" => "Nux Vomica",
    "Op." => "Opium",
    "Petr." => "Petroleum",
    "Ph-ac." => "Phosphoricum Acidum", "Phos. Ac." => "Phosphoricum Acidum",
    "Phos." => "Phosphorus", "Phos" => "Phosphorus",
    "Phyt." => "Phytolacca Decandra", "Phytolacca" => "Phytolacca Decandra",
    "Plat." => "Platina",
    "Plb." => "Plumbum Metallicum",
    "Podo." => "Podophyllum Peltatum",
    "Psor." => "Psorinum",
    "Puls." => "Pulsatilla Nigricans", "Puls" => "Pulsatilla Nigricans", "Pulsatilla" => "Pulsatilla Nigricans",
    "Pyrog." => "Pyrogenium",
    "Ran-b." => "Ranunculus Bulbosus",
    "Rhod." => "Rhododendron Chrysanthum",
    "Rhus-t." => "Rhus Toxicodendron", "Rhus Tox." => "Rhus Toxicodendron", "Rhus Tox" => "Rhus Toxicodendron",
    "Rumx." => "Rumex Crispus",
    "Ruta" => "Ruta Graveolens",
    "Sabad." => "Sabadilla",
    "Sabin." => "Sabina",
    "Samb." => "Sambucus Nigra",
    "Sang." => "Sanguinaria Canadensis", "Sanguinaria" => "Sanguinaria Canadensis",
    "Sec." => "Secale Cornutum",
    "Sep." => "Sepia Officinalis", "Sepia" => "Sepia Officinalis",
    "Sil." => "Silicea Terra", "Silicea" => "Silicea Terra", "Silica" => "Silicea Terra",
    "Spig." => "Spigelia Anthelmia",
    "Spong." => "Spongia Tosta", "Spongia" => "Spongia Tosta",
    "Stann." => "Stannum Metallicum",
    "Staph." => "Staphysagria",
    "Stict." => "Sticta Pulmonaria",
    "Stram." => "Stramonium",
    "Sulph." => "Sulphur", "Sulph" => "Sulphur", "Sulfur" => "Sulphur",
    "Symph." => "Symphytum Officinale", "Symphytum" => "Symphytum Officinale",
    "Tab." => "Tabacum",
    "Thuj." => "Thuja Occidentalis", "Thuya" => "Thuja Occidentalis", "Thuya Occidentalis" => "Thuja Occidentalis",
    "Tub." => "Tuberculinum",
    "Urt-u." => "Urtica Urens",
    "Valer." => "Valeriana Officinalis",
    "Verat." => "Veratrum Album", "Veratrum" => "Veratrum Album",
    "Zinc." => "Zincum Metallicum", "Zincum" => "Zincum Metallicum"
  }.freeze

  # Pre-built case-insensitive lookup table — O(1) lookup instead of O(n)
  # iteration on every call.
  DOWNCASE_LOOKUP = ABBREVIATIONS.each_with_object({}) { |(k, v), h| h[k.downcase] = v }.freeze

  def self.normalize(name)
    return nil if name.blank?
    normalized = name.strip

    mapped = DOWNCASE_LOOKUP[normalized.downcase]
    if mapped
      Rails.logger.info("RemedyNormalizer: #{normalized.inspect} → #{mapped.inspect}") if mapped != normalized
      return mapped
    end

    # Titlecase
    normalized = normalized.split(/\s+/).map(&:capitalize).join(" ")

    # Try fuzzy match against dictionary
    matched = RemedyDictionary.find_match(normalized)
    if matched && matched != normalized
      Rails.logger.info("RemedyNormalizer: fuzzy #{normalized.inspect} → #{matched.inspect}")
    end
    matched || normalized
  end
end
