class RemedyDictionary
  # Comprehensive list of homeopathic remedy names from standard pharmacopoeia
  # Sources: Boericke's Materia Medica, Boiron/UNDA/Cemon catalogs, Kent's Repertory
  REMEDIES = Set.new(%w[
    Abies\ Canadensis
    Abies\ Nigra
    Abrotanum
    Absinthium
    Acalypha\ Indica
    Aceticum\ Acidum
    Aconitum\ Napellus
    Actaea\ Racemosa
    Actaea\ Spicata
    Adonis\ Vernalis
    Aesculus\ Hippocastanum
    Aethusa\ Cynapium
    Agaricus\ Muscarius
    Agnus\ Castus
    Agraphis\ Nutans
    Ailanthus\ Glandulosa
    Aletris\ Farinosa
    Allium\ Cepa
    Allium\ Sativum
    Aloe\ Socotrina
    Alumina
    Alumina\ Silicata
    Ambra\ Grisea
    Ammoniacum\ Gummi
    Ammonium\ Benzoicum
    Ammonium\ Bromatum
    Ammonium\ Carbonicum
    Ammonium\ Causticum
    Ammonium\ Muriaticum
    Ammonium\ Phosphoricum
    Amylenum\ Nitrosum
    Anacardium\ Orientale
    Anantherum\ Muricatum
    Angustura\ Vera
    Antimonium\ Arsenicicum
    Antimonium\ Crudum
    Antimonium\ Sulphuratum\ Aureum
    Antimonium\ Tartaricum
    Antipyrinum
    Apis\ Mellifica
    Apocynum\ Cannabinum
    Aranea\ Diadema
    Aralia\ Racemosa
    Argentum\ Metallicum
    Argentum\ Nitricum
    Arnica\ Montana
    Arsenicum\ Album
    Arsenicum\ Hydrogenisatum
    Arsenicum\ Iodatum
    Arsenicum\ Metallicum
    Arsenicum\ Sulphuratum\ Flavum
    Artemisia\ Vulgaris
    Arum\ Dracontium
    Arum\ Maculatum
    Arum\ Triphyllum
    Arundo\ Mauritanica
    Asa\ Foetida
    Asarum\ Europaeum
    Asclepias\ Tuberosa
    Asparagus\ Officinalis
    Asterias\ Rubens
    Astragalus\ Menziesii
    Aurum\ Arsenicicum
    Aurum\ Iodatum
    Aurum\ Metallicum
    Aurum\ Muriaticum
    Aurum\ Muriaticum\ Natronatum
    Aurum\ Sulphuratum
    Avena\ Sativa
    Bacillinum
    Badiaga
    Baptisia\ Tinctoria
    Baryta\ Acetica
    Baryta\ Carbonica
    Baryta\ Iodata
    Baryta\ Muriatica
    Belladonna
    Bellis\ Perennis
    Benzoicum\ Acidum
    Berberis\ Aquifolium
    Berberis\ Vulgaris
    Bismuthum\ Subnitricum
    Blatta\ Orientalis
    Boletus\ Laricis
    Borax
    Bothrops\ Lanceolatus
    Bovista
    Bromium
    Bryonia
    Bufo\ Rana
    Cactus\ Grandiflorus
    Cadmium\ Sulphuratum
    Caladium\ Seguinum
    Calcarea\ Arsenicosa
    Calcarea\ Carbonica
    Calcarea\ Fluorica
    Calcarea\ Iodata
    Calcarea\ Phosphorica
    Calcarea\ Silicata
    Calcarea\ Sulphurica
    Calendula\ Officinalis
    Caltha\ Palustris
    Camphora
    Cannabis\ Indica
    Cannabis\ Sativa
    Cantharis
    Capsicum\ Annuum
    Carbo\ Animalis
    Carbo\ Vegetabilis
    Carboneum\ Sulphuratum
    Carcinosinum
    Carduus\ Marianus
    Carlsbad
    Cascarilla
    Castoreum
    Caulophyllum\ Thalictroides
    Causticum
    Ceanothus\ Americanus
    Cedron
    Cenchris\ Contortrix
    Cephalanthus\ Occidentalis
    Cereus\ Bonplandii
    Cereus\ Serpentinus
    Chamomilla
    Chelidonium\ Majus
    Chelone\ Glabra
    Chenopodium\ Anthelminticum
    Chimaphila\ Umbellata
    China\ Rubra
    China\ Officinalis
    Chininum\ Arsenicosum
    Chininum\ Muriaticum
    Chininum\ Sulphuricum
    Chionanthus\ Virginica
    Chloralum
    Chloroformum
    Cholesterinum
    Chromicum\ Acidum
    Cicuta\ Virosa
    Cimex\ Lectularius
    Cimicifuga\ Racemosa
    Cina
    Cineraria\ Maritima
    Cinnabar
    Cinnamomum
    Cistus\ Canadensis
    Clematis\ Erecta
    Cobaltum\ Metallicum
    Coca
    Coccinella\ Septempunctata
    Cocculus\ Indicus
    Coccus\ Cacti
    Codeinum
    Coffea\ Cruda
    Colchicum\ Autumnale
    Collinsonia\ Canadensis
    Colocynthis
    Comocladia\ Dentata
    Conchiolinum
    Condurango
    Conium\ Maculatum
    Convallaria\ Majalis
    Copaiva
    Corallium\ Rubrum
    Coriaria\ Ruscifolia
    Cornus\ Circinata
    Crataegus\ Oxyacantha
    Crocus\ Sativus
    Crotalus\ Cascavella
    Crotalus\ Horridus
    Croton\ Tiglium
    Cubeba
    Cucurbita\ Pepo
    Culex\ Musca
    Cuprum\ Aceticum
    Cuprum\ Arsenicicum
    Cuprum\ Metallicum
    Curare
    Cyclamen\ Europaeum
    Cypripedium\ Pubescens
    Damiana
    Daphne\ Indica
    Digitalis\ Purpurea
    Dioscorea\ Villosa
    Diphterinum
    Dirca\ Palustris
    Dolichos\ Pruriens
    Doryphora
    Drosera\ Rotundifolia
    Duboisinum
    Dulcamara
    Echinacea\ Angustifolia
    Elaps\ Corallinus
    Elaterium
    Epigea\ Repens
    Epiphegus\ Virginiana
    Equisetum\ Hyemale
    Erechthites\ Hieracifolia
    Eriodictyon\ Californicum
    Eryngium\ Aquaticum
    Eucalyptus\ Globulus
    Eugenia\ Jambos
    Euonymus\ Atropurpureus
    Eupatorium\ Perfoliatum
    Eupatorium\ Purpureum
    Euphorbia\ Lathyris
    Euphorbium
    Euphrasia\ Officinalis
    Fagopyrum\ Esculentum
    Fel\ Tauri
    Ferrum\ Arsenicicum
    Ferrum\ Iodatum
    Ferrum\ Metallicum
    Ferrum\ Muriaticum
    Ferrum\ Phosphoricum
    Ficus\ Religiosa
    Filix\ Mas
    Fluoricum\ Acidum
    Formica\ Rufa
    Fraxinus\ Americana
    Fucus\ Vesiculosus
    Galeocerdo\ Tigrinum
    Galium\ Aparine
    Gambogia
    Gelsemium\ Sempervirens
    Gentiana\ Cruciata
    Gentiana\ Lutea
    Geranium\ Maculatum
    Gettysburg\ Aqua
    Ginkgo\ Biloba
    Ginseng
    Glonoinum
    Gnaphalium\ Polycephalum
    Gossypium\ Herbaceum
    Granatum
    Graphites
    Gratiola\ Officinalis
    Grindelia\ Robusta
    Guaiacum\ Officinale
    Guarana
    Gymnema\ Sylvestre
    Hamamelis\ Virginiana
    Hekla\ Lava
    Helleborus\ Niger
    Helonias\ Dioica
    Hepar\ Sulphuris\ Calcareum
    Hepatica\ Triloba
    Hippomanes
    Hippozaeninum
    Histaminum
    Hura\ Brasiliensis
    Hydrangea\ Arborescens
    Hydrastis\ Canadensis
    Hydrocotyle\ Asiatica
    Hydrocyanicum\ Acidum
    Hydrofluoricum\ Acidum
    Hyoscyamus\ Niger
    Hypericum\ Perforatum
    Iberis\ Amara
    Ignatia\ Amara
    Ilex\ Aquifolium
    Illicium\ Anisatum
    Indium\ Metallicum
    Influenzinum
    Insulinum
    Iodum
    Ipecacuanha
    Iris\ Tenax
    Iris\ Versicolor
    Jaborandi
    Jacaranda\ Caroba
    Jalapa
    Jatropha\ Curcas
    Juglans\ Cinerea
    Juglans\ Regia
    Juncus\ Effusus
    Juniperus\ Communis
    Kali\ Arsenicosum
    Kali\ Bichromicum
    Kali\ Bromatum
    Kali\ Carbonicum
    Kali\ Chloricum
    Kali\ Cyanatum
    Kali\ Ferrocyanatum
    Kali\ Iodatum
    Kali\ Muriaticum
    Kali\ Nitricum
    Kali\ Permanganicum
    Kali\ Phosphoricum
    Kali\ Sulphuricum
    Kalium\ Bichromicum
    Kalium\ Carbonicum
    Kalium\ Muriaticum
    Kalium\ Phosphoricum
    Kalium\ Sulphuricum
    Kalmia\ Latifolia
    Kamala
    Kreosotum
    Lac\ Caninum
    Lac\ Defloratum
    Lac\ Felinum
    Lachnanthes\ Tinctoria
    Lachesis\ Mutus
    Lachnantes
    Lacticum\ Acidum
    Lactuca\ Virosa
    Lapis\ Albus
    Lathyrus\ Sativus
    Latrodectus\ Mactans
    Laurocerasus
    Ledum\ Palustre
    Lemna\ Minor
    Leptandra\ Virginica
    Liatris\ Spicata
    Lilium\ Tigrinum
    Limulus\ Cyclops
    Linum\ Catharticum
    Lithium\ Carbonicum
    Lobelia\ Inflata
    Lolium\ Temulentum
    Luesinum
    Lupulus\ Humulus
    Lycopersicum\ Esculentum
    Lycopodium\ Clavatum
    Lycopus\ Virginicus
    Lyssin
    Magnesia\ Carbonica
    Magnesia\ Muriatica
    Magnesia\ Phosphorica
    Magnesia\ Sulphurica
    Magnetis\ Polus\ Arcticus
    Magnetis\ Polus\ Australis
    Malandrinum
    Mancinella
    Mandragora
    Manganum\ Aceticum
    Manganum\ Metallicum
    Medorrhinum
    Medusa
    Melilotus\ Officinalis
    Menispermum\ Canadense
    Mentha\ Piperita
    Menyanthes\ Trifoliata
    Mephitis\ Putorius
    Mercurius\ Corrosivus
    Mercurius\ Cyanatus
    Mercurius\ Dulcis
    Mercurius\ Iodatus\ Flavus
    Mercurius\ Iodatus\ Ruber
    Mercurius\ Solubilis
    Mercurius\ Sulphuricus
    Mercurius\ Vivus
    Methylene\ Blue
    Mezereum
    Millefolium
    Mimosa\ Pudica
    Mitchella\ Repens
    Morphinum
    Moschus
    Murex\ Purpurea
    Muriaticum\ Acidum
    Mygale\ Lasiodora
    Myrica\ Cerifera
    Myristica\ Sebifera
    Naja\ Tripudians
    Naphthalinum
    Narcissus
    Natrum\ Arsenicosum
    Natrum\ Carbonicum
    Natrum\ Fluoratum
    Natrum\ Muriaticum
    Natrum\ Phosphoricum
    Natrum\ Sulphuricum
    Niccolum\ Metallicum
    Nitricum\ Acidum
    Nitri\ Spiritus\ Dulcis
    Nuphar\ Luteum
    Nux\ Moschata
    Nux\ Vomica
    Ocimum\ Canum
    Oenanthe\ Crocata
    Oleum\ Animale
    Oleum\ Jecoris\ Aselli
    Onosmodium\ Virginianum
    Opium
    Opuntia\ Vulgaris
    Origanum\ Majorana
    Ornithogalum\ Umbellatum
    Osmium
    Oxalicum\ Acidum
    Oxydendrum\ Arboreum
    Ozone
    Paeonia\ Officinalis
    Palladium
    Pancreatinum
    Paris\ Quadrifolia
    Pareira\ Brava
    Parietaria
    Passiflora\ Incarnata
    Paullinia\ Sorbilis
    Pediculus\ Capitis
    Penthorum\ Sedoides
    Petroleum
    Petroselinum\ Sativum
    Phellandrium\ Aquaticum
    Phosphoricum\ Acidum
    Phosphorus
    Physostigma\ Venenosum
    Phytolacca\ Decandra
    Picricum\ Acidum
    Pilocarpinum\ Muriaticum
    Pimenta\ Officinalis
    Pinus\ Sylvestris
    Piper\ Methysticum
    Piper\ Nigrum
    Pix\ Liquida
    Plantago\ Major
    Platina
    Plectranthus\ Fruticosus
    Plumbum\ Metallicum
    Plumbum\ Iodatum
    Podophyllum\ Peltatum
    Polygonum\ Punctatum
    Polytrichum\ Juniperinum
    Populus\ Tremuloides
    Pothos\ Foetidus
    Primula\ Obconica
    Primula\ Veris
    Prinos\ Verticillatus
    Psorinum
    Ptelea\ Trifoliata
    Pulex\ Irritans
    Pulsatilla\ Nigricans
    Pyrethrum\ Parthenium
    Pyrogenium
    Quassia\ Amara
    Radium\ Bromatum
    Ranunculus\ Bulbosus
    Ranunculus\ Sceleratus
    Raphanus\ Sativus
    Ratanhia\ Peruviana
    Rauwolfia\ Serpentina
    Rheum\ Palmatum
    Rhododendron\ Chrysanthum
    Rhus\ Glabra
    Rhus\ Toxicodendron
    Rhus\ Venenata
    Ricinus\ Communis
    Robinia\ Pseudo-acacia
    Rosa\ Damascena
    Rosmarinus\ Officinalis
    Rumex\ Crispus
    Ruta\ Graveolens
    Sabadilla
    Sabina
    Saccharum\ Lactis
    Saccharum\ Officinale
    Salix\ Nigra
    Sambucus\ Nigra
    Sanguinaria\ Canadensis
    Sanguinarinum\ Nitricum
    Sanicula\ Aqua
    Santoninum
    Saponaria\ Officinalis
    Sarracenia\ Purpurea
    Sarsaparilla
    Sassafras\ Officinale
    Scilla\ Maritima
    Scrophularia\ Nodosa
    Scutellaria\ Lateriflora
    Secale\ Cornutum
    Selenium\ Metallicum
    Sempervivum\ Tectorum
    Senecio\ Aureus
    Senega
    Senna
    Sepia\ Officinalis
    Siegesbeckia\ Orientalis
    Silicea\ Terra
    Sinapis\ Nigra
    Sol
    Solidago\ Virgaurea
    Spigelia\ Anthelmia
    Spongia\ Tosta
    Squilla\ Maritima
    Stannum\ Metallicum
    Staphysagria
    Stellaria\ Media
    Sticta\ Pulmonaria
    Stillingia\ Sylvatica
    Stramonium
    Strontium\ Carbonicum
    Strophanthus\ Hispidus
    Strychninum
    Sulphur
    Sulphuricum\ Acidum
    Sulphur\ Iodatum
    Sumbul
    Symphytum\ Officinale
    Syphilinum
    Tabacum
    Tanacetum\ Vulgare
    Taraxacum\ Officinale
    Tarentula\ Cubensis
    Tarentula\ Hispanica
    Taxus\ Baccata
    Tellurium\ Metallicum
    Terebinthinae\ Oleum
    Teucrium\ Marum\ Verum
    Thallium\ Metallicum
    Thea\ Chinensis
    Theridion\ Curassavicum
    Thiosinaminum
    Thuja\ Occidentalis
    Thyroidinum
    Tilia\ Europaea
    Titanium\ Metallicum
    Trillium\ Pendulum
    Trinitrotoluene
    Triticum\ Repens
    Tuberculinum
    Tuberculinum\ Bovinum
    Tuberculinum\ Koch
    Turnera\ Diffusa
    Tussilago\ Farfara
    Upas\ Tiente
    Uranium\ Nitricum
    Urtica\ Urens
    Usnea\ Barbata
    Ustilago\ Maydis
    Uva\ Ursi
    Valeriana\ Officinalis
    Variolinum
    Veratrum\ Album
    Veratrum\ Viride
    Verbascum\ Thapsus
    Viburnum\ Opulus
    Viburnum\ Prunifolium
    Vinca\ Minor
    Viola\ Odorata
    Viola\ Tricolor
    Vipera\ Berus
    Viscum\ Album
    Wyethia\ Helenoides
    Xanthoxylum\ Fraxineum
    Xerophyllum\ Asphodeloides
    X-Ray
    Yohimbinum
    Yucca\ Filamentosa
    Zincum\ Metallicum
    Zincum\ Muriaticum
    Zincum\ Phosphoricum
    Zincum\ Valerianicum
    Zingiber\ Officinale
    Zizia\ Aurea
  ].map(&:freeze)).freeze

  # Downcased lookup for fast matching
  REMEDIES_DOWNCASED = REMEDIES.each_with_object({}) { |name, h| h[name.downcase] = name }.freeze

  def self.find_match(input)
    return nil if input.blank?
    normalized = input.strip

    # 1. Exact match (case-insensitive)
    if (exact = REMEDIES_DOWNCASED[normalized.downcase])
      return exact
    end

    # 2. Starts-with match — pick the LONGEST (most specific) dictionary prefix,
    #    not merely the first in insertion order. Handles "Belladonna 30CH" →
    #    "Belladonna" while NOT collapsing "Sulphur Iodatum 30CH" → "Sulphur"
    #    (which would silently pool granules into the wrong remedy).
    best_prefix = nil
    REMEDIES_DOWNCASED.each do |downcased, canonical|
      next unless normalized.downcase.start_with?(downcased)
      best_prefix = canonical if best_prefix.nil? || downcased.length > best_prefix.length
    end
    return best_prefix if best_prefix

    # 3. Reverse starts-with (dictionary entry starts with input: "Bell" → "Belladonna")
    best = nil
    REMEDIES_DOWNCASED.each do |downcased, canonical|
      if downcased.start_with?(normalized.downcase) && normalized.length >= 4
        best = canonical if best.nil? || canonical.length < best.length
      end
    end
    return best if best

    # 4. Edit distance for close matches (max 2 edits for names >= 5 chars)
    if normalized.length >= 5
      best_distance = 3
      REMEDIES_DOWNCASED.each do |downcased, canonical|
        next if (downcased.length - normalized.downcase.length).abs > 2
        dist = levenshtein(normalized.downcase, downcased)
        if dist < best_distance
          best_distance = dist
          best = canonical
        end
      end
      return best if best_distance <= 2
    end

    nil
  end

  # Whether the text can only mean one remedy: its name, a known abbreviation, or
  # the start of a single name ("Lachesis", but not "Natrum").
  def self.identifies?(text)
    typed = text.strip.downcase
    return true if REMEDIES_DOWNCASED.key?(typed) || RemedyNormalizer::DOWNCASE_LOOKUP.key?(typed)

    candidates = REMEDIES_DOWNCASED.filter_map { |downcased, canonical| canonical if downcased.start_with?(typed) }
    candidates == [ RemedyNormalizer.normalize(text) ]
  end

  # Names to suggest for something typed, best first: the name itself, the one it
  # abbreviates, names starting with it, names with a later word starting with
  # it, then close spellings. Shorter names win within a group.
  def self.search(query, limit: 10)
    typed = query.to_s.squish.downcase
    return [] if typed.empty?

    abbreviated = RemedyNormalizer::DOWNCASE_LOOKUP[typed]
    word_count = typed.split.size
    ranked = REMEDIES_DOWNCASED.filter_map do |downcased, canonical|
      rank =
        if downcased == typed then 0
        elsif canonical == abbreviated then 1
        elsif downcased.start_with?(typed) then 2
        elsif downcased.include?(" #{typed}") then 3
        elsif (distance = misspelling_distance(typed, downcased.split.first(word_count).join(" "))) then 3 + distance
        end
      [ rank, canonical.length, canonical ] if rank
    end
    ranked.min(limit).map(&:last)
  end

  # Edits between two spellings, nil when they are too different or too short to tell.
  def self.misspelling_distance(typed, name)
    return if typed.length < 5 || (name.length - typed.length).abs > 2

    distance = levenshtein(typed, name)
    distance if distance <= 2
  end
  private_class_method :misspelling_distance

  def self.levenshtein(s, t)
    m = s.length
    n = t.length
    return n if m.zero?
    return m if n.zero?

    d = Array.new(m + 1) { |i| i }
    (1..n).each do |j|
      prev = d[0]
      d[0] = j
      (1..m).each do |i|
        temp = d[i]
        d[i] = if s[i - 1] == t[j - 1]
          prev
        else
          [ prev + 1, d[i] + 1, d[i - 1] + 1 ].min
        end
        prev = temp
      end
    end
    d[m]
  end
end
