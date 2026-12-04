"""
EPOWER Fact Table Populator — Snowflake Stored Procedure Handler

Populates all fact/transactional tables with dates anchored to CURRENT_DATE(),
ensuring temporal overlap with VPP telemetry (last 60 days).

Tables generated:
  1. sales_fact          — ~45,000 contracts (today - 4 years → yesterday)
  2. customer_products   — ~49,000 product ownership records (EPOWER sales + customer-owned devices)
  3. billing_history     — ~0.9M monthly billing records for all customers (today - 3 years → last month)
  4. service_logs        — 10,000 customer service tickets (today - 3 years → yesterday)
  5. finance_transactions — 30,000 financial transactions (today - 4 years → yesterday)
  6. marketing_campaign_fact — 16,000 campaign metrics (today - 4 years → yesterday)
  7. hr_employee_fact    — ~7,000 HR records (hire date → today)
  8. sf_accounts         — 20,000 Salesforce accounts (from customer_dim)
  9. sf_opportunities    — 50,000 CRM opportunities (today - 5 years → yesterday)
  10. sf_contacts        — 75,000 CRM contacts (today - 5 years → yesterday)

Business rules:
  - Device ownership: ~26% solar, ~14% heat pump, ~10% wallbox (houses, not apartments)
  - EPOWER sold 60% of solar systems, 55% of heat pumps and 60% of wallboxes; the rest
    were customer-owned when the customer joined (CUSTOMER_PRODUCTS only, no sale)
  - EPOWER device sales per year: ~770 solar, ~390 heat pumps, ~300 wallboxes
  - A customer buys each device at most once (one-off CAPEX amount)
  - Every customer has one electricity contract; ~45% of non-heat-pump customers have gas
  - Heat pumps run on a separate heat pump tariff (§ 14a EnWG), billed as
    'Heat Pump Electricity'; heat pump buyers who switched from gas stop gas billing
  - Billing includes seasonal patterns and product-specific consumption adjustments
  - Service tickets have realistic sentiment/priority based on description keywords

Data realism enhancements (v2):
  - Regional product specialization (South=Solar, North=HeatPump, West=Gewerbe)
  - YoY growth trend (+15%) and seasonal sales patterns
  - Segment-dependent contract values (device prices 1.5x Kleingewerbe, 3x Gewerbe)
  - Regional service clusters (East: installation complaints from fast growth)
  - Temporal service trends (winter = heat pump issues)
  - HR with stable department assignments and realistic career paths

Usage:
  This module is uploaded to @EPOWER_OPS.EPOWER_STAGE/code/ and referenced via
  IMPORTS in the CREATE PROCEDURE statement. The handler function is called by:
    CALL EPOWER_DEMO.EPOWER_OPS.POPULATE_FACT_TABLES();
"""

import pandas as pd
import numpy as np
from datetime import date, timedelta
import random


def populate_fact_tables(session):
    random.seed(42)
    np.random.seed(42)

    today = date.today()
    sales_start = today - timedelta(days=4*365)
    sales_end = today - timedelta(days=1)
    billing_start_year = (today - timedelta(days=3*365)).year
    billing_end_year = today.year
    billing_end_month = today.month - 1 if today.month > 1 else 12
    billing_end_year_adj = billing_end_year if today.month > 1 else billing_end_year - 1

    NUM_CUSTOMERS = 20000
    NUM_SERVICE_LOGS = 10000
    SALES_YEARS = 4  # length of the sales window (sales_start → sales_end)
    results = []

    customer_df = session.table("EPOWER_DEMO.EPOWER_GOLD.CUSTOMER_DIM").to_pandas()
    product_df = session.table("EPOWER_DEMO.EPOWER_GOLD.PRODUCT_DIM").to_pandas()
    employee_df = session.table("EPOWER_DEMO.EPOWER_GOLD.EMPLOYEE_DIM").to_pandas()

    # Region keys: 400=North, 401=South, 402=West, 403=East
    REGION_NORTH = 400
    REGION_SOUTH = 401
    REGION_WEST = 402
    REGION_EAST = 403

    PRODUCT_PRICING = {
        1:  {'cmin': 0,     'cmax': 0,     'omin': 900,  'omax': 1200},
        2:  {'cmin': 0,     'cmax': 0,     'omin': 1200, 'omax': 1500},
        3:  {'cmin': 0,     'cmax': 0,     'omin': 1400, 'omax': 1800},
        4:  {'cmin': 0,     'cmax': 0,     'omin': 1200, 'omax': 1800},
        5:  {'cmin': 0,     'cmax': 0,     'omin': 1800, 'omax': 2400},
        6:  {'cmin': 12000, 'cmax': 16000, 'omin': 200,  'omax': 400},
        7:  {'cmin': 16000, 'cmax': 22000, 'omin': 300,  'omax': 500},
        8:  {'cmin': 24000, 'cmax': 30000, 'omin': 400,  'omax': 600},
        9:  {'cmin': 18000, 'cmax': 24000, 'omin': 600,  'omax': 900},
        10: {'cmin': 28000, 'cmax': 35000, 'omin': 400,  'omax': 700},
        11: {'cmin': 0,     'cmax': 0,     'omin': 0,    'omax': 0},
        12: {'cmin': 399,   'cmax': 599,   'omin': 60,   'omax': 120},
        13: {'cmin': 1400,  'cmax': 1900,  'omin': 0,    'omax': 0},
        14: {'cmin': 2200,  'cmax': 3000,  'omin': 0,    'omax': 0},
        15: {'cmin': 0,     'cmax': 0,     'omin': 600,  'omax': 1200},
    }

    # Segment-specific sizing: businesses buy larger installations and use more energy.
    # - capex_mult: device price factor (larger solar/heat pump systems)
    # - opex_mult / units_mult: tariff value and kWh factor (higher consumption)
    SEGMENT_SIZING = {
        'Privatkunde': {'capex_mult': 1.0, 'opex_mult': 1.0, 'units_mult': 1},
        'Kleingewerbe': {'capex_mult': 1.5, 'opex_mult': 1.8, 'units_mult': 3},
        'Gewerbekunde': {'capex_mult': 3.0, 'opex_mult': 3.5, 'units_mult': 8},
    }

    elec = [1, 2, 3]
    gas = [4, 5]
    sol = [6, 7, 8]
    hp = [9, 10]
    sh = [11, 12]
    ev = [13, 14, 15]
    wallbox = [13, 14]

    cl = customer_df.set_index('CUSTOMER_KEY')
    all_customers = sorted(int(k) for k in cl.index)

    def to_region(v):
        try:
            return int(v)
        except (TypeError, ValueError):
            return REGION_WEST

    region_of = {int(r['CUSTOMER_KEY']): to_region(r['REGION_KEY']) for _, r in customer_df.iterrows()}
    type_of = {int(r['CUSTOMER_KEY']): r['CUSTOMER_TYPE'] or 'Privatkunde' for _, r in customer_df.iterrows()}
    housing_of = {int(r['CUSTOMER_KEY']): r['HOUSING_TYPE'] for _, r in customer_df.iterrows()}

    # Device ownership: number of owners and the share EPOWER sold (the rest were
    # customer-owned when the customer joined). Over the SALES_YEARS window this gives
    # ~770 solar, ~390 heat pump and ~300 wallbox sales per year.
    OWNERSHIP = {
        'solar':   {'owners': 5130, 'epower_share': 0.60},
        'hp':      {'owners': 2840, 'epower_share': 0.55},
        'wallbox': {'owners': 2000, 'epower_share': 0.60},
    }
    # Devices need a house: apartments rarely own solar, heat pumps or wallboxes
    HOUSING_FACTOR = {'Einfamilienhaus': 1.0, 'Reihenhaus': 0.7, 'Gewerbeimmobilie': 0.6,
                      'Mehrfamilienhaus': 0.25, 'Wohnung': 0.05}
    # Regional specialization — Solar more likely in South, HP in North
    SOLAR_REGION = {REGION_SOUTH: 1.4, REGION_WEST: 1.0, REGION_EAST: 0.95, REGION_NORTH: 0.8}
    HP_REGION = {REGION_NORTH: 1.3, REGION_EAST: 1.2, REGION_WEST: 1.0, REGION_SOUTH: 0.9}

    def pick_owners(weights, n):
        """Weighted sample of n distinct customers (deterministic via np seed)."""
        keys = np.array(sorted(weights))
        w = np.array([weights[k] for k in keys], dtype=float)
        idx = np.random.choice(len(keys), size=n, replace=False, p=w / w.sum())
        return set(int(k) for k in keys[idx])

    def split_epower(owners, share):
        """Split owners into (sold by EPOWER, customer-owned before joining)."""
        ordered = sorted(owners)
        random.shuffle(ordered)
        n = round(len(ordered) * share)
        return set(ordered[:n]), set(ordered[n:])

    house = {ck: HOUSING_FACTOR.get(housing_of[ck], 0.3) for ck in all_customers}
    solar_owners = pick_owners(
        {ck: house[ck] * SOLAR_REGION.get(region_of[ck], 1.0) for ck in all_customers},
        OWNERSHIP['solar']['owners'])
    # Solar owners are more likely to add a heat pump and much more likely to add a wallbox
    hp_owners = pick_owners(
        {ck: house[ck] * HP_REGION.get(region_of[ck], 1.0) * (2.0 if ck in solar_owners else 1.0)
         for ck in all_customers},
        OWNERSHIP['hp']['owners'])
    wallbox_owners = pick_owners(
        {ck: house[ck] * (6.0 if ck in solar_owners else 1.0) for ck in all_customers},
        OWNERSHIP['wallbox']['owners'])

    solar_sold, solar_owned = split_epower(solar_owners, OWNERSHIP['solar']['epower_share'])
    hp_sold, hp_owned = split_epower(hp_owners, OWNERSHIP['hp']['epower_share'])
    wallbox_sold, wallbox_owned = split_epower(wallbox_owners, OWNERSHIP['wallbox']['epower_share'])

    # Gas: ~45% of customers without a heat pump heat with gas. Half of the heat pump
    # buyers switched from an EPOWER gas contract when their heat pump was installed.
    gas_customers = set(ck for ck in all_customers if ck not in hp_owners and random.random() < 0.45)
    gas_switchers = set(ck for ck in sorted(hp_sold) if random.random() < 0.50)

    def rd(s, e):
        return s + timedelta(days=random.randint(0, max((e - s).days, 1)))

    def rd_with_trend(s, e, bias=0.7):
        """Generate a date with YoY growth trend — more recent dates more likely."""
        total_days = (e - s).days
        if total_days <= 0:
            return s
        # Use a power distribution: exponent < 1 skews toward recent
        r = random.random() ** bias  # 0.7 = mild bias, 0.85 = milder (device sales)
        return s + timedelta(days=int(r * total_days))

    def rd_seasonal_sales(s, e, product_keys, bias=0.7):
        """Generate date with seasonality: Solar peaks Mar-Jun, HP peaks Sep-Nov."""
        import calendar
        d = rd_with_trend(s, e, bias)
        month = d.month
        is_solar = any(pk in sol for pk in product_keys) if isinstance(product_keys, (list, set)) else product_keys in sol
        is_hp = any(pk in hp for pk in product_keys) if isinstance(product_keys, (list, set)) else product_keys in hp

        def safe_replace_month(dt, new_month):
            max_day = calendar.monthrange(dt.year, new_month)[1]
            return dt.replace(month=new_month, day=min(dt.day, max_day))

        if is_solar:
            solar_weight = {1: 0.4, 2: 0.6, 3: 0.9, 4: 1.0, 5: 1.0, 6: 0.9, 7: 0.7, 8: 0.6, 9: 0.5, 10: 0.4, 11: 0.3, 12: 0.3}
            if random.random() > solar_weight.get(month, 0.5):
                d = safe_replace_month(d, random.choice([3, 4, 5, 6]))
        elif is_hp:
            hp_weight = {1: 0.5, 2: 0.4, 3: 0.3, 4: 0.3, 5: 0.3, 6: 0.3, 7: 0.4, 8: 0.6, 9: 0.9, 10: 1.0, 11: 0.9, 12: 0.7}
            if random.random() > hp_weight.get(month, 0.5):
                d = safe_replace_month(d, random.choice([9, 10, 11]))
        return d

    def ds(d):
        return d.isoformat() if isinstance(d, date) else str(d)[:10]

    # =========================================================================
    # 1. SALES_FACT (~45,000 contracts)
    # =========================================================================
    contracts = []
    owned_devices = []  # customer-owned devices: CUSTOMER_PRODUCTS only, no sale
    cid = 1

    def sizing_of(ck):
        return SEGMENT_SIZING.get(type_of[ck], SEGMENT_SIZING['Privatkunde'])

    def add_contract(ck, pk, d, amt, units):
        nonlocal cid
        contracts.append({
            'SALE_ID': cid, 'DATE': ds(d),
            'CUSTOMER_KEY': ck, 'PRODUCT_KEY': pk,
            'SALES_REP_KEY': random.randint(1, 500),
            'REGION_KEY': region_of[ck],
            'VENDOR_KEY': random.randint(1, 200),
            'AMOUNT': round(amt, 2), 'UNITS': units
        })
        cid += 1

    def capex_amount(ck, pk):
        p = PRODUCT_PRICING[pk]
        return random.uniform(p['cmin'], p['cmax']) * sizing_of(ck)['capex_mult']

    def opex_amount(ck, pk):
        p = PRODUCT_PRICING[pk]
        return random.uniform(p['omin'], p['omax']) * sizing_of(ck)['opex_mult']

    def solar_product(ck):
        # South gets premium solar with battery (product 8) more often
        if region_of[ck] == REGION_SOUTH:
            return random.choices(sol, weights=[0.2, 0.2, 0.6])[0]
        return random.choices(sol, weights=[0.25, 0.25, 0.5])[0]

    def hp_product(ck):
        # North gets premium HP (product 10) more often
        if region_of[ck] == REGION_NORTH:
            return random.choices(hp, weights=[0.3, 0.7])[0]
        return random.choice(hp)

    def wallbox_product(ck):
        # Businesses prefer the 22 kW wallbox
        if type_of[ck] == 'Privatkunde':
            return random.choices(wallbox, weights=[0.55, 0.45])[0]
        return random.choices(wallbox, weights=[0.2, 0.8])[0]

    # Device sale dates first: a customer's join date (electricity contract) must not
    # be later than their first EPOWER device purchase.
    device_sales = []  # (ck, pk, date)
    for owners, product_fn in [(solar_sold, solar_product), (hp_sold, hp_product),
                               (wallbox_sold, wallbox_product)]:
        for ck in sorted(owners):
            pk = product_fn(ck)
            device_sales.append((ck, pk, rd_seasonal_sales(sales_start, sales_end, pk, bias=0.85)))

    first_device = {}
    for ck, _, d in device_sales:
        first_device[ck] = min(d, first_device.get(ck, d))

    join_date = {}
    for ck in all_customers:
        jd = rd_with_trend(sales_start, sales_end)
        if ck in first_device and first_device[ck] < jd:
            jd = max(sales_start, first_device[ck] - timedelta(days=random.randint(0, 60)))
        join_date[ck] = jd

    # Electricity: every customer has exactly one supply contract (amount = first-year value)
    for ck in all_customers:
        pk = random.choice(elec)
        u = max(int(random.gauss(3500, 1000)), 1500) * sizing_of(ck)['units_mult']
        add_contract(ck, pk, join_date[ck], opex_amount(ck, pk), u)

    # Gas: heating customers without a heat pump, plus heat pump buyers who switched from gas
    for ck in sorted(gas_customers | gas_switchers):
        pk = random.choice(gas)
        u = random.randint(10000, 25000) * sizing_of(ck)['units_mult']
        add_contract(ck, pk, join_date[ck], opex_amount(ck, pk), u)

    # Devices sold by EPOWER: one-off CAPEX amount, each device at most once per customer
    for ck, pk, d in device_sales:
        add_contract(ck, pk, d, capex_amount(ck, pk), sizing_of(ck)['units_mult'])

    # Customer-owned devices: registered with EPOWER when the customer joined, no sale
    for owners, product_fn in [(solar_owned, solar_product), (hp_owned, hp_product),
                               (wallbox_owned, wallbox_product)]:
        for ck in sorted(owners):
            owned_devices.append((ck, product_fn(ck), join_date[ck]))

    # Smart Meter (free) for 30% of customers; Home Energy Manager mostly for device owners
    device_owners = solar_owners | hp_owners
    for ck in all_customers:
        if random.random() < 0.30:
            add_contract(ck, 11, rd_with_trend(join_date[ck], sales_end), 0, 1)
        if random.random() < (0.40 if ck in device_owners else 0.02):
            d = rd_with_trend(join_date[ck], sales_end)
            add_contract(ck, 12, d, capex_amount(ck, 12), sizing_of(ck)['units_mult'])

    # EV charging tariff: most wallbox owners, plus a few EV drivers who charge elsewhere
    for ck in all_customers:
        if random.random() < (0.60 if ck in wallbox_owners else 0.01):
            d = rd_with_trend(join_date[ck], sales_end)
            u = random.randint(2000, 3500) * sizing_of(ck)['units_mult']
            add_contract(ck, 15, d, opex_amount(ck, 15), u)

    contracts.sort(key=lambda c: (c['DATE'], c['SALE_ID']))
    for i, con in enumerate(contracts, start=1):
        con['SALE_ID'] = i

    sdf = pd.DataFrame(contracts)
    session.sql("TRUNCATE TABLE EPOWER_DEMO.EPOWER_GOLD.SALES_FACT").collect()
    session.write_pandas(sdf, "SALES_FACT", database="EPOWER_DEMO", schema="EPOWER_GOLD", overwrite=False)
    results.append(f"sales_fact: {len(sdf):,} rows")

    # =========================================================================
    # 2. CUSTOMER_PRODUCTS (EPOWER sales + customer-owned devices)
    # =========================================================================
    pi = product_df.set_index('PRODUCT_KEY')
    cpl = []
    cpid = 1
    cpm = {}

    def add_ownership(ck, pk, acq_date, channel):
        nonlocal cpid
        if pk in cpm.setdefault(ck, set()):
            return
        cpm[ck].add(pk)
        pinfo = pi.loc[pk]
        cpl.append({
            'CUSTOMER_PRODUCT_ID': cpid, 'CUSTOMER_KEY': ck, 'PRODUCT_KEY': pk,
            'CATEGORY_KEY': int(pinfo['CATEGORY_KEY']),
            'CATEGORY_NAME': pinfo['CATEGORY_NAME'],
            'ACQUISITION_DATE': acq_date,
            'STATUS': random.choices(['Active', 'Inactive'], weights=[0.95, 0.05])[0],
            'ACQUISITION_CHANNEL': channel
        })
        cpid += 1

    for _, r in sdf.iterrows():
        add_ownership(int(r['CUSTOMER_KEY']), int(r['PRODUCT_KEY']), r['DATE'], 'EPOWER')
    for ck, pk, d in owned_devices:
        add_ownership(ck, pk, ds(d), 'Customer-owned')

    cpdf = pd.DataFrame(cpl)
    session.sql("TRUNCATE TABLE EPOWER_DEMO.EPOWER_GOLD.CUSTOMER_PRODUCTS").collect()
    session.write_pandas(cpdf, "CUSTOMER_PRODUCTS", database="EPOWER_DEMO", schema="EPOWER_GOLD", overwrite=False)
    results.append(f"customer_products: {len(cpdf):,} rows")

    hps = set(cpdf[cpdf['CATEGORY_NAME'] == 'Heat Pumps']['CUSTOMER_KEY'].unique())
    ss = set(cpdf[cpdf['CATEGORY_NAME'] == 'Solar & Storage']['CUSTOMER_KEY'].unique())
    evs = set(cpdf[cpdf['CATEGORY_NAME'] == 'E-Mobility']['CUSTOMER_KEY'].unique())
    batteries = set(cpdf[cpdf['PRODUCT_KEY'] == 8]['CUSTOMER_KEY'].unique())
    wallbox_keys = set(cpdf[cpdf['PRODUCT_KEY'].isin(wallbox)]['CUSTOMER_KEY'].unique())
    # Heat pump in operation since (sale date, or join date for customer-owned heat pumps)
    hp_since = (cpdf[cpdf['CATEGORY_NAME'] == 'Heat Pumps']
                .groupby('CUSTOMER_KEY')['ACQUISITION_DATE'].min().to_dict())

    # =========================================================================
    # 3. BILLING_HISTORY (all customers, from the month they joined)
    # =========================================================================
    bill = []
    bid = 1

    gas_billed = gas_customers | gas_switchers
    # Most customers were already supplied before the billing window; their contract
    # date in SALES_FACT is the latest contract start. Newer customers are billed from joining.
    long_standing = set(ck for ck in all_customers if random.random() < 0.65)
    # Heat pump electricity follows the heating season (plus hot water all year)
    hp_season = {1: 1.7, 2: 1.6, 3: 1.3, 4: 0.9, 5: 0.6, 6: 0.45, 7: 0.4, 8: 0.4,
                 9: 0.55, 10: 0.9, 11: 1.4, 12: 1.8}

    def payment_status():
        return random.choices(['Bezahlt', 'Offen', 'Ueberfaellig'], weights=[0.88, 0.08, 0.04])[0]

    for ck in all_customers:
        housing = housing_of[ck]
        ctype = type_of[ck]

        # Base consumption depends on segment (household / business electricity, gas heating)
        if ctype == 'Gewerbekunde':
            be = {'Einfamilienhaus': 25000, 'Reihenhaus': 20000, 'Wohnung': 15000,
                  'Mehrfamilienhaus': 18000, 'Gewerbeimmobilie': 45000}.get(housing, 30000)
            bg = {'Einfamilienhaus': 50000, 'Reihenhaus': 40000, 'Wohnung': 25000,
                  'Mehrfamilienhaus': 35000, 'Gewerbeimmobilie': 80000}.get(housing, 50000)
        elif ctype == 'Kleingewerbe':
            be = {'Einfamilienhaus': 8000, 'Reihenhaus': 7000, 'Wohnung': 5000,
                  'Mehrfamilienhaus': 6000, 'Gewerbeimmobilie': 18000}.get(housing, 8000)
            bg = {'Einfamilienhaus': 22000, 'Reihenhaus': 18000, 'Wohnung': 10000,
                  'Mehrfamilienhaus': 14000, 'Gewerbeimmobilie': 40000}.get(housing, 20000)
        else:  # Privatkunde
            be = {'Einfamilienhaus': 4200, 'Reihenhaus': 3200, 'Wohnung': 2000,
                  'Mehrfamilienhaus': 2800, 'Gewerbeimmobilie': 12000}.get(housing, 3000)
            bg = {'Einfamilienhaus': 16000, 'Reihenhaus': 12000, 'Wohnung': 6000,
                  'Mehrfamilienhaus': 10000, 'Gewerbeimmobilie': 30000}.get(housing, 15000)

        hhp = ck in hps
        hsl = ck in ss
        hev = ck in evs

        if hev:
            be += random.randint(2000, 3500)
        if hsl:
            # Solar self-consumption lowers the electricity bought from EPOWER
            be = int(be * random.uniform(0.50, 0.70))

        # Heat pump: separate meter and heat pump tariff (§ 14a EnWG), larger systems for business
        hp_kwh = 0
        hp_start = None
        if hhp:
            hp_kwh = random.randint(3500, 5500) * sizing_of(ck)['capex_mult']
            if hsl:
                hp_kwh = int(hp_kwh * 0.85)
            hs = date.fromisoformat(str(hp_since[ck])[:10])
            hp_start = date(hs.year, hs.month, 1)

        if ck in long_standing:
            first_month = date(billing_start_year, 1, 1)
        else:
            first_month = date(join_date[ck].year, join_date[ck].month, 1)

        for yr in range(billing_start_year, billing_end_year_adj + 1):
            for mo in range(1, 13):
                if yr == billing_end_year_adj and mo > billing_end_month:
                    continue
                month_start = date(yr, mo, 1)
                if month_start < first_month:
                    continue

                hp_on = hhp and month_start >= hp_start
                ug = ck in gas_billed and not hp_on

                se = {1: 1.3, 2: 1.3, 3: 1.1, 11: 1.2, 12: 1.4, 6: 0.75, 7: 0.7, 8: 0.7}.get(mo, 1.0)
                sg = {1: 1.8, 2: 1.7, 3: 1.4, 4: 0.8, 5: 0.4, 6: 0.2, 7: 0.15, 8: 0.15, 9: 0.3, 10: 0.7, 11: 1.3, 12: 1.6}.get(mo, 1.0)

                ke = int(max(be, 1200) / 12 * se * random.uniform(0.85, 1.15))
                bill.append({
                    'BILLING_ID': bid, 'CUSTOMER_KEY': ck,
                    'BILLING_DATE': f"{yr}-{mo:02d}-15",
                    'BILLING_TYPE': 'Electricity',
                    'CONSUMPTION_KWH': ke,
                    'AMOUNT': round(ke * random.uniform(0.30, 0.40) + 12.50, 2),
                    'PAYMENT_STATUS': payment_status()
                })
                bid += 1

                kg = int(bg / 12 * sg * random.uniform(0.80, 1.20))
                if ug and kg > 50:
                    bill.append({
                        'BILLING_ID': bid, 'CUSTOMER_KEY': ck,
                        'BILLING_DATE': f"{yr}-{mo:02d}-15",
                        'BILLING_TYPE': 'Gas',
                        'CONSUMPTION_KWH': kg,
                        'AMOUNT': round(kg * random.uniform(0.09, 0.13) + 8.90, 2),
                        'PAYMENT_STATUS': payment_status()
                    })
                    bid += 1

                if hp_on:
                    kh = int(hp_kwh / 12 * hp_season[mo] * random.uniform(0.85, 1.15))
                    bill.append({
                        'BILLING_ID': bid, 'CUSTOMER_KEY': ck,
                        'BILLING_DATE': f"{yr}-{mo:02d}-15",
                        'BILLING_TYPE': 'Heat Pump Electricity',
                        'CONSUMPTION_KWH': kh,
                        'AMOUNT': round(kh * random.uniform(0.20, 0.26) + 10.00, 2),
                        'PAYMENT_STATUS': payment_status()
                    })
                    bid += 1

    bdf = pd.DataFrame(bill)
    session.sql("TRUNCATE TABLE EPOWER_DEMO.EPOWER_GOLD.BILLING_HISTORY").collect()
    session.write_pandas(bdf, "BILLING_HISTORY", database="EPOWER_DEMO", schema="EPOWER_GOLD", overwrite=False)
    results.append(f"billing_history: {len(bdf):,} rows")

    # =========================================================================
    # 4. SERVICE_LOGS (10,000 tickets)
    # =========================================================================
    ticket_types = [
        ('Smart Meter', 'Installation'), ('Rechnung', 'Abrechnung'),
        ('Waermepumpe', 'Technisch'), ('Solar', 'Technisch'),
        ('Tarif', 'Vertrag'), ('Wallbox', 'E-Mobility'),
        ('Allgemein', 'Service'), ('Speicher', 'Technisch'),
    ]
    desc_map = {
        'Smart Meter': ['Smart Meter Installation angefragt', 'Smart Meter defekt', 'Smart Meter Ablesung fehlerhaft', 'Smart Meter zeigt keine Daten', 'Smart Meter App funktioniert nicht'],
        'Rechnung': ['Rechnungsfrage', 'Unstimmigkeit in Rechnung', 'Zahlungsplan angefragt', 'Abschlag zu hoch', 'Abschlag anpassen', 'Gutschrift angefragt'],
        'Waermepumpe': ['Waermepumpe Stoerung', 'Wartung angefragt', 'Effizienz zu niedrig', 'Waermepumpe laeuft nicht', 'Geraeuschentwicklung zu hoch', 'Fehlercode E01 angezeigt'],
        'Solar': ['Solaranlage Ertrag niedrig', 'Wechselrichter Fehler', 'Monitoring nicht verfuegbar', 'Solaranlage produziert nicht', 'Einspeiseverguetung Frage'],
        'Tarif': ['Tarifwechsel angefragt', 'Kuendigung', 'Umzug melden', 'Vertragsverlaengerung', 'Preisgarantie Frage', 'Oekostrom Umstellung'],
        'Wallbox': ['Wallbox Installation angefragt', 'Wallbox defekt', 'Ladekarte Probleme', 'Wallbox laedt nicht', 'App-Verbindung unterbrochen'],
        'Allgemein': ['Allgemeine Anfrage', 'Beschwerde', 'Lob', 'Informationsanfrage', 'Kontaktdaten aendern'],
        'Speicher': ['Batteriespeicher Stoerung', 'Speicher laedt nicht', 'Kapazitaet gesunken'],
    }

    # Regional ticket type weights — East has more installation complaints (fast growth)
    region_ticket_weights = {
        REGION_EAST: {'Smart Meter': 0.20, 'Rechnung': 0.10, 'Waermepumpe': 0.15, 'Solar': 0.20, 'Tarif': 0.10, 'Wallbox': 0.05, 'Allgemein': 0.10, 'Speicher': 0.10},
        REGION_NORTH: {'Smart Meter': 0.10, 'Rechnung': 0.15, 'Waermepumpe': 0.25, 'Solar': 0.10, 'Tarif': 0.12, 'Wallbox': 0.08, 'Allgemein': 0.12, 'Speicher': 0.08},
        REGION_SOUTH: {'Smart Meter': 0.10, 'Rechnung': 0.15, 'Waermepumpe': 0.10, 'Solar': 0.25, 'Tarif': 0.12, 'Wallbox': 0.10, 'Allgemein': 0.10, 'Speicher': 0.08},
        REGION_WEST: {'Smart Meter': 0.12, 'Rechnung': 0.15, 'Waermepumpe': 0.12, 'Solar': 0.12, 'Tarif': 0.12, 'Wallbox': 0.15, 'Allgemein': 0.12, 'Speicher': 0.08},
    }

    svc_start = today - timedelta(days=3 * 365)
    svc_end = today - timedelta(days=1)
    svl = []

    topic_owners = {'Waermepumpe': sorted(hps), 'Solar': sorted(ss),
                    'Speicher': sorted(batteries), 'Wallbox': sorted(wallbox_keys)}
    device_owner_set = {t: set(v) for t, v in topic_owners.items()}

    for lid in range(1, NUM_SERVICE_LOGS + 1):
        # Seasonal: more tickets in winter (HP issues) and summer (solar issues)
        ld = rd(svc_start, svc_end)
        month = ld.month

        ck = random.randint(1, NUM_CUSTOMERS)
        try:
            region = int(cl.loc[ck]['REGION_KEY'])
        except (KeyError, TypeError):
            region = REGION_WEST

        # Select topic based on region weights
        weights = region_ticket_weights.get(region, region_ticket_weights[REGION_WEST])
        topics = list(weights.keys())
        topic_weights = list(weights.values())

        # Seasonal adjustment: boost HP in winter, Solar in summer
        adj_weights = list(topic_weights)
        if month in [11, 12, 1, 2]:
            hp_idx = topics.index('Waermepumpe')
            adj_weights[hp_idx] *= 1.8
        elif month in [6, 7, 8]:
            sol_idx = topics.index('Solar')
            adj_weights[sol_idx] *= 1.5

        topic = random.choices(topics, weights=adj_weights)[0]
        # Device tickets come from customers who own that device
        device_owner_pool = topic_owners.get(topic)
        if device_owner_pool and ck not in device_owner_set[topic]:
            ck = random.choice(device_owner_pool)
            region = region_of.get(ck, REGION_WEST)
        cat = dict(ticket_types)[topic]
        desc = random.choice(desc_map[topic])

        if 'defekt' in desc or 'Stoerung' in desc or 'Beschwerde' in desc or 'nicht' in desc:
            sent = 'Negativ'
            pri = random.choices(['Niedrig', 'Mittel', 'Hoch', 'Kritisch'], weights=[0.1, 0.3, 0.4, 0.2])[0]
        elif 'Lob' in desc:
            sent = 'Positiv'
            pri = 'Niedrig'
        else:
            sent = random.choices(['Positiv', 'Neutral', 'Negativ'], weights=[0.15, 0.65, 0.20])[0]
            pri = random.choices(['Niedrig', 'Mittel', 'Hoch', 'Kritisch'], weights=[0.3, 0.5, 0.15, 0.05])[0]

        # East region: higher negative sentiment (growing pains)
        if region == REGION_EAST and sent == 'Neutral' and random.random() < 0.25:
            sent = 'Negativ'
            pri = random.choices(['Mittel', 'Hoch', 'Kritisch'], weights=[0.4, 0.4, 0.2])[0]

        rdd = random.randint(0, 14) if pri in ['Niedrig', 'Mittel'] else random.randint(0, 7)
        svl.append({
            'LOG_ID': lid, 'CUSTOMER_KEY': ck,
            'LOG_DATE': ds(ld), 'TOPIC': topic, 'CATEGORY': cat,
            'DESCRIPTION': desc, 'SENTIMENT': sent,
            'CHANNEL': random.choice(['Telefon', 'Email', 'Chat', 'App']),
            'PRIORITY': pri,
            'RESOLUTION_DATE': ds(ld + timedelta(days=rdd)),
            'AGENT_KEY': random.randint(1, 200)
        })

    svdf = pd.DataFrame(svl)
    session.sql("TRUNCATE TABLE EPOWER_DEMO.EPOWER_GOLD.SERVICE_LOGS").collect()
    session.write_pandas(svdf, "SERVICE_LOGS", database="EPOWER_DEMO", schema="EPOWER_GOLD", overwrite=False)
    results.append(f"service_logs: {len(svdf):,} rows")

    # =========================================================================
    # 5. FINANCE_TRANSACTIONS (30,000 rows)
    # =========================================================================
    fin_start = today - timedelta(days=4 * 365)
    fin_end = today - timedelta(days=1)
    fl = []

    for tid in range(1, 30001):
        td = rd(fin_start, fin_end)
        ak = random.choices([1, 2, 3], weights=[0.4, 0.4, 0.2])[0]
        amt = round(random.uniform(50, 5000) if ak == 1 else random.uniform(10, 2000), 2)
        aps = random.choices(['Approved', 'Pending', 'Rejected'], weights=[0.85, 0.10, 0.05])[0]
        fl.append({
            'TRANSACTION_ID': tid, 'DATE': ds(td), 'ACCOUNT_KEY': ak,
            'DEPARTMENT_KEY': random.randint(10, 40), 'VENDOR_KEY': random.randint(1, 200),
            'PRODUCT_KEY': random.randint(1, 15), 'CUSTOMER_KEY': random.randint(1, NUM_CUSTOMERS),
            'AMOUNT': amt, 'APPROVAL_STATUS': aps,
            'PROCUREMENT_METHOD': random.choice(['Vertrag', 'Ausschreibung', 'Direktvergabe']),
            'APPROVER_ID': random.randint(1, 1000) if aps != 'Pending' else None,
            'APPROVAL_DATE': ds(td + timedelta(days=random.randint(1, 7))) if aps != 'Pending' else None,
            'PURCHASE_ORDER_NUMBER': f"PO-{random.randint(100000, 999999)}" if random.random() > 0.3 else None,
            'CONTRACT_REFERENCE': f"VTR-{td.year}-{random.randint(1000, 9999)}" if random.random() > 0.4 else None
        })

    fdf = pd.DataFrame(fl)
    session.sql("TRUNCATE TABLE EPOWER_DEMO.EPOWER_GOLD.FINANCE_TRANSACTIONS").collect()
    session.write_pandas(fdf, "FINANCE_TRANSACTIONS", database="EPOWER_DEMO", schema="EPOWER_GOLD", overwrite=False)
    results.append(f"finance_transactions: {len(fdf):,} rows")

    # =========================================================================
    # 6. MARKETING_CAMPAIGN_FACT (16,000 rows)
    # =========================================================================
    ml = []
    for fid in range(1, 16001):
        ml.append({
            'CAMPAIGN_FACT_ID': fid, 'DATE': ds(rd(fin_start, fin_end)),
            'CAMPAIGN_KEY': random.randint(1, 100), 'PRODUCT_KEY': random.randint(1, 15),
            'CHANNEL_KEY': random.choice([600, 601, 602, 603, 604, 605]),
            'REGION_KEY': random.choice([400, 401, 402, 403]),
            'SPEND': round(random.uniform(50, 500), 2),
            'LEADS_GENERATED': random.randint(5, 100),
            'IMPRESSIONS': random.randint(100, 15000)
        })

    mdf = pd.DataFrame(ml)
    session.sql("TRUNCATE TABLE EPOWER_DEMO.EPOWER_GOLD.MARKETING_CAMPAIGN_FACT").collect()
    session.write_pandas(mdf, "MARKETING_CAMPAIGN_FACT", database="EPOWER_DEMO", schema="EPOWER_GOLD", overwrite=False)
    results.append(f"marketing_campaign_fact: {len(mdf):,} rows")

    # =========================================================================
    # 7. HR_EMPLOYEE_FACT (~7,000 rows)
    # =========================================================================
    hrl = []
    hid = 1

    for _, emp in employee_df.iterrows():
        ek = int(emp['EMPLOYEE_KEY'])
        try:
            hd = date.fromisoformat(str(emp['HIRE_DATE'])[:10])
        except (ValueError, TypeError):
            hd = today - timedelta(days=1000)

        # Stable department/job based on employee key (not random each snapshot)
        dept_key = 10 + (hash(f"dept_{ek}") % 31)
        job_key = 800 + (hash(f"job_{ek}") % 16)
        loc_key = 900 + (hash(f"loc_{ek}") % 12)

        sal = 35000 + (hash(f"salary_{ek}") % 50000)
        lft = (hash(f"left_{ek}") % 100) < 15
        pl = hd + timedelta(days=180)
        ld = None
        if lft and pl < today:
            lr = (today - pl).days
            if lr > 0:
                ld = pl + timedelta(days=hash(f"leave_day_{ek}") % lr)

        cd = hd
        promotion_count = 0
        while cd < today:
            att = 1 if ld and cd >= ld else 0
            hrl.append({
                'HR_FACT_ID': hid, 'DATE': ds(cd), 'EMPLOYEE_KEY': ek,
                'DEPARTMENT_KEY': dept_key,
                'JOB_KEY': job_key + promotion_count,  # Advance job level on promotion
                'LOCATION_KEY': loc_key,
                'SALARY': sal, 'ATTRITION_FLAG': att
            })
            hid += 1
            if att == 1:
                break
            cd += timedelta(days=random.randint(180, 360))
            # Promotion: 15% chance per period (realistic career progression)
            if random.random() < 0.15:
                sal = int(sal * random.uniform(1.05, 1.15))
                promotion_count = min(promotion_count + 1, 5)
            elif random.random() < 0.08:
                sal = int(sal * random.uniform(1.02, 1.04))  # Cost of living raise

    hdf = pd.DataFrame(hrl)
    session.sql("TRUNCATE TABLE EPOWER_DEMO.EPOWER_GOLD.HR_EMPLOYEE_FACT").collect()
    session.write_pandas(hdf, "HR_EMPLOYEE_FACT", database="EPOWER_DEMO", schema="EPOWER_GOLD", overwrite=False)
    results.append(f"hr_employee_fact: {len(hdf):,} rows")

    # =========================================================================
    # 8. SF_ACCOUNTS (20,000 rows)
    # =========================================================================
    sal_list = []
    for _, c in customer_df.iterrows():
        ck = int(c['CUSTOMER_KEY'])
        sal_list.append({
            'ACCOUNT_ID': f"ACC{ck:06d}", 'ACCOUNT_NAME': c['CUSTOMER_NAME'],
            'CUSTOMER_KEY': ck, 'INDUSTRY': c['CUSTOMER_TYPE'], 'VERTICAL': 'Energy',
            'BILLING_STREET': c['ADDRESS'], 'BILLING_CITY': c['CITY'],
            'BILLING_STATE': c['STATE'], 'BILLING_POSTAL_CODE': c['ZIP'],
            'ACCOUNT_TYPE': random.choice(['Kunde', 'Interessent', 'Partner']),
            'ANNUAL_REVENUE': random.randint(0, 500000) if c['CUSTOMER_TYPE'] == 'Privatkunde' else random.randint(100000, 5000000),
            'EMPLOYEES': 1 if c['CUSTOMER_TYPE'] == 'Privatkunde' else random.choice([5, 10, 25, 50, 100]),
            'CREATED_DATE': ds(rd(today - timedelta(days=5 * 365), today - timedelta(days=2 * 365)))
        })

    sadf = pd.DataFrame(sal_list)
    session.sql("TRUNCATE TABLE EPOWER_DEMO.EPOWER_GOLD.SF_ACCOUNTS").collect()
    session.write_pandas(sadf, "SF_ACCOUNTS", database="EPOWER_DEMO", schema="EPOWER_GOLD", overwrite=False)
    results.append(f"sf_accounts: {len(sadf):,} rows")

    # =========================================================================
    # 9. SF_OPPORTUNITIES (50,000 rows)
    # =========================================================================
    stages = ['Closed Won', 'Closed Lost', 'Verhandlung', 'Angebot', 'Qualifizierung', 'Interessent']
    leads = ['Webseite', 'Empfehlung', 'Messe', 'Telefonakquise', 'Partner', 'Social Media']
    opp_start = today - timedelta(days=5 * 365)
    opp_end = today - timedelta(days=1)
    opl = []

    for i in range(1, 50001):
        cd = rd(opp_start, opp_end)
        st = random.choices(stages, weights=[0.25, 0.15, 0.15, 0.20, 0.15, 0.10])[0]
        pb = 100.0 if st == 'Closed Won' else (0.0 if st == 'Closed Lost' else random.uniform(10, 80))
        opl.append({
            'OPPORTUNITY_ID': f"OPP{i:08d}",
            'SALE_ID': i if st == 'Closed Won' and i <= len(sdf) else None,
            'ACCOUNT_ID': f"ACC{random.randint(1, NUM_CUSTOMERS):06d}",
            'OPPORTUNITY_NAME': f"Opportunity {i}", 'STAGE_NAME': st,
            'AMOUNT': round(random.uniform(500, 50000), 2),
            'PROBABILITY': round(pb, 1),
            'CLOSE_DATE': ds(cd + timedelta(days=random.randint(30, 180))),
            'CREATED_DATE': ds(cd),
            'LEAD_SOURCE': random.choice(leads),
            'TYPE': random.choice(['Neukunde', 'Bestandskunde - Upgrade', 'Bestandskunde - Zusatzprodukt']),
            'CAMPAIGN_ID': random.randint(1, 16000) if random.random() > 0.3 else None
        })

    odf = pd.DataFrame(opl)
    session.sql("TRUNCATE TABLE EPOWER_DEMO.EPOWER_GOLD.SF_OPPORTUNITIES").collect()
    session.write_pandas(odf, "SF_OPPORTUNITIES", database="EPOWER_DEMO", schema="EPOWER_GOLD", overwrite=False)
    results.append(f"sf_opportunities: {len(odf):,} rows")

    # =========================================================================
    # 10. SF_CONTACTS (75,000 rows)
    # =========================================================================
    cnl = []
    for i in range(1, 75001):
        cd = rd(opp_start, opp_end)
        fn = f"Vorname{i % 5000}"
        ln = f"Nachname{i % 8000}"
        cnl.append({
            'CONTACT_ID': f"CON{i:08d}",
            'OPPORTUNITY_ID': f"OPP{random.randint(1, 50000):08d}",
            'ACCOUNT_ID': f"ACC{random.randint(1, NUM_CUSTOMERS):06d}",
            'FIRST_NAME': fn, 'LAST_NAME': ln,
            'EMAIL': f"{fn.lower()}.{ln.lower()}@{random.choice(['gmail.com', 'web.de', 'gmx.de', 't-online.de', 'outlook.de'])}",
            'PHONE': f"+49 {random.randint(151, 179)} {random.randint(1000000, 9999999)}",
            'TITLE': random.choice(['Hausbesitzer', 'Eigentuemer', 'Geschaeftsfuehrer', 'Facility Manager', 'Technischer Leiter']),
            'DEPARTMENT': random.choice(['Privat', 'Verwaltung', 'Technik', 'Einkauf']),
            'LEAD_SOURCE': random.choice(leads),
            'CAMPAIGN_NO': random.randint(1, 16000) if random.random() > 0.4 else None,
            'CREATED_DATE': ds(cd)
        })

    cdf = pd.DataFrame(cnl)
    session.sql("TRUNCATE TABLE EPOWER_DEMO.EPOWER_GOLD.SF_CONTACTS").collect()
    session.write_pandas(cdf, "SF_CONTACTS", database="EPOWER_DEMO", schema="EPOWER_GOLD", overwrite=False)
    results.append(f"sf_contacts: {len(cdf):,} rows")

    return f"Domain data generated (anchored to {today}):\n" + "\n".join(results)
