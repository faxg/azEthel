package cli

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"regexp"
	"sort"
	"strings"
	"time"

	"github.com/shopspring/decimal"
)

const pricesURL = "https://prices.azure.com/api/retail/prices"

type priceItem struct {
	Product  string          `json:"productName"`
	SKU      string          `json:"skuName"`
	Meter    string          `json:"meterName"`
	Region   string          `json:"armRegionName"`
	Unit     string          `json:"unitOfMeasure"`
	Currency string          `json:"currencyCode"`
	Type     string          `json:"type"`
	Primary  bool            `json:"isPrimaryMeterRegion"`
	Price    json.RawMessage `json:"retailPrice"`
	Minimum  json.RawMessage `json:"tierMinimumUnits"`
}

type CostItem struct {
	Name    string `json:"name"`
	Status  Status `json:"status"`
	Monthly string `json:"monthly_usd,omitempty"`
	Detail  string `json:"detail"`
}

type CostEstimate struct {
	Currency    string     `json:"currency"`
	RetrievedAt string     `json:"retrieved_at"`
	Assumptions []string   `json:"assumptions"`
	Items       []CostItem `json:"items"`
	Subtotal    string     `json:"partial_subtotal_usd,omitempty"`
	TotalStatus Status     `json:"total_status"`
	Exclusions  []string   `json:"exclusions"`
}

type pricing struct{ client *http.Client }

func trustedPriceURL(raw string) bool {
	u, err := url.Parse(raw)
	return err == nil && u.Scheme == "https" && u.Host == "prices.azure.com" && u.User == nil
}

func (p pricing) retailItems(ctx context.Context, filter string) ([]priceItem, error) {
	next := pricesURL + "?" + url.Values{"api-version": {"2023-01-01-preview"}, "$filter": {filter}}.Encode()
	client := *p.client
	client.CheckRedirect = func(req *http.Request, via []*http.Request) error {
		if !trustedPriceURL(req.URL.String()) || len(via) >= 10 {
			return fmt.Errorf("unexpected pricing redirect")
		}
		return nil
	}
	var items []priceItem
	for page := 0; page < 20; page++ {
		if !trustedPriceURL(next) {
			return nil, fmt.Errorf("the pricing API returned an unexpected pagination URL")
		}
		req, err := http.NewRequestWithContext(ctx, http.MethodGet, next, nil)
		if err != nil {
			return nil, fmt.Errorf("could not create pricing request")
		}
		response, err := client.Do(req)
		if err != nil {
			if ctx.Err() != nil {
				return nil, ctx.Err()
			}
			return nil, fmt.Errorf("Azure retail prices could not be retrieved; check network access")
		}
		body, readErr := io.ReadAll(io.LimitReader(response.Body, 8*1024*1024+1))
		closeErr := response.Body.Close()
		if readErr != nil || closeErr != nil {
			return nil, fmt.Errorf("could not read Azure retail prices")
		}
		if response.StatusCode != http.StatusOK {
			return nil, fmt.Errorf("Azure retail prices returned HTTP %d; retry later", response.StatusCode)
		}
		if len(body) > 8*1024*1024 {
			return nil, fmt.Errorf("Azure retail prices response exceeded the size limit")
		}
		var data struct {
			Items []json.RawMessage `json:"Items"`
			Next  *string           `json:"NextPageLink"`
		}
		if json.Unmarshal(body, &data) != nil || data.Items == nil {
			return nil, fmt.Errorf("Azure retail prices returned an unexpected response")
		}
		for _, raw := range data.Items {
			var item priceItem
			if string(raw) == "null" || json.Unmarshal(raw, &item) != nil {
				return nil, fmt.Errorf("Azure retail prices returned an invalid price item")
			}
			items = append(items, item)
		}
		if data.Next == nil {
			return items, nil
		}
		if *data.Next == "" {
			return nil, fmt.Errorf("Azure retail prices returned an invalid pagination link")
		}
		next = *data.Next
	}
	return nil, fmt.Errorf("Azure retail prices returned too many pages")
}

var regionPattern = regexp.MustCompile(`^[a-z0-9]+$`)
var postgresShape = regexp.MustCompile(`(?i)^Standard_([BDE])(\d+)([a-z]*)_v(\d+)$`)

func baseFilter(service, location string) (string, error) {
	filter := "serviceName eq '" + service + "' and priceType eq 'Consumption'"
	if location != "" {
		if !regionPattern.MatchString(location) {
			return "", fmt.Errorf("use an Azure region name such as westeurope")
		}
		filter += " and armRegionName eq '" + location + "'"
	}
	return filter, nil
}

func priceNumber(raw json.RawMessage) (decimal.Decimal, error) {
	var value decimal.Decimal
	if len(raw) == 0 || string(raw) == "null" || json.Unmarshal(raw, &value) != nil || value.IsNegative() {
		return decimal.Zero, fmt.Errorf("invalid nonnegative price or tier")
	}
	return value, nil
}

func itemPrice(item priceItem) (decimal.Decimal, error) {
	if item.Currency != "USD" {
		return decimal.Zero, fmt.Errorf("retail price is not in USD")
	}
	return priceNumber(item.Price)
}

func exactRate(items []priceItem, label, unit string, match func(priceItem) bool) (decimal.Decimal, error) {
	var matches []priceItem
	for _, item := range items {
		if item.Primary && item.Type == "Consumption" && item.Unit == unit && match(item) {
			matches = append(matches, item)
		}
	}
	if len(matches) != 1 {
		return decimal.Zero, fmt.Errorf("could not identify one unambiguous primary %s retail price", label)
	}
	return itemPrice(matches[0])
}

func tieredRate(items []priceItem, label, unit string, quantity decimal.Decimal, match func(priceItem) bool) (decimal.Decimal, error) {
	type tier struct{ minimum, rate decimal.Decimal }
	var tiers []tier
	for _, item := range items {
		if !item.Primary || item.Type != "Consumption" || item.Unit != unit || !match(item) {
			continue
		}
		minimum := decimal.Zero
		var err error
		if len(item.Minimum) != 0 {
			minimum, err = priceNumber(item.Minimum)
			if err != nil {
				return decimal.Zero, err
			}
		}
		rate, err := itemPrice(item)
		if err != nil {
			return decimal.Zero, err
		}
		tiers = append(tiers, tier{minimum, rate})
	}
	sort.Slice(tiers, func(i, j int) bool { return tiers[i].minimum.LessThan(tiers[j].minimum) })
	if len(tiers) == 0 || !tiers[0].minimum.IsZero() {
		return decimal.Zero, fmt.Errorf("could not identify unambiguous primary %s price tiers", label)
	}
	for i := 1; i < len(tiers); i++ {
		if tiers[i].minimum.Equal(tiers[i-1].minimum) {
			return decimal.Zero, fmt.Errorf("duplicate %s price tier", label)
		}
	}
	cost := decimal.Zero
	for i, tier := range tiers {
		maximum := quantity
		if i+1 < len(tiers) {
			maximum = decimal.Min(maximum, tiers[i+1].minimum)
		}
		billed := decimal.Max(decimal.Zero, maximum.Sub(tier.minimum))
		cost = cost.Add(billed.Mul(tier.rate))
	}
	return cost, nil
}

func postgresSKUShape(sku, tier string) (string, decimal.Decimal, error) {
	parts := postgresShape.FindStringSubmatch(sku)
	if parts == nil {
		return "", decimal.Zero, fmt.Errorf("selected PostgreSQL SKU family is not mapped to an unambiguous retail price")
	}
	family := strings.ToUpper(parts[1])
	labels := map[string][2]string{
		"B": {"Burstable", "Burstable B Series Compute"},
		"D": {"GeneralPurpose", "General Purpose D" + strings.ToLower(parts[3]) + "v" + parts[4] + " Series Compute"},
		"E": {"MemoryOptimized", "Memory Optimized E" + strings.ToLower(parts[3]) + "v" + parts[4] + " Series Compute"},
	}
	if tier != labels[family][0] {
		return "", decimal.Zero, fmt.Errorf("%s requires the %s PostgreSQL tier", sku, labels[family][0])
	}
	cores, err := decimal.NewFromString(parts[2])
	if err != nil || !cores.IsPositive() {
		return "", decimal.Zero, fmt.Errorf("invalid PostgreSQL vCore count")
	}
	return labels[family][1], cores, nil
}

func (p pricing) estimate(ctx context.Context, location, sku, tier string) CostEstimate {
	result := CostEstimate{
		Currency: "USD", RetrievedAt: time.Now().UTC().Format(time.RFC3339), TotalStatus: Unknown,
		Items: []CostItem{},
		Assumptions: []string{
			"Pay-as-you-go USD; excludes taxes and discounts. Final phase includes PostgreSQL.",
			"One Linux Standard_D8as_v5 app node runs 730 hours/month.",
			"50 GB hot LRS Blob data, 5 GB Log Analytics ingestion, 128 GB PostgreSQL storage.",
			"AKS Automatic system nodes are not billed to the customer; surge/extra user nodes excluded.",
			"Public Azure Retail Prices API; PostgreSQL backup allowance assumed sufficient.",
		},
		Exclusions: []string{
			"ACR image storage/build usage beyond Basic allowances; Key Vault operations.",
			"Gateway, load balancer, public IP, private DNS queries, disks and network data transfer.",
			"Additional AKS user nodes or transient surge nodes; actual workload sizing is not verified.",
			"Backup consumption above the included allowance.",
			"AI deployment and token usage; model compatibility and usage are not verified.",
		},
	}
	if location == "" {
		result.Items = append(result.Items, CostItem{Name: "pricing", Status: Unknown, Detail: "No prices were looked up: select an application region. ACR Basic has a global price; its lookup was also skipped."})
		return result
	}
	if !regionPattern.MatchString(location) {
		result.Items = append(result.Items, CostItem{Name: "pricing", Status: Unknown, Detail: "Use an Azure region name such as westeurope; no prices were looked up."})
		return result
	}
	hours := decimal.NewFromInt(730)
	subtotal, priced := decimal.Zero, false
	add := func(label string, amount decimal.Decimal, detail string, err error) {
		item := CostItem{Name: label, Status: Pass, Monthly: amount.StringFixed(2), Detail: detail}
		if err != nil {
			item.Status, item.Monthly, item.Detail = Unknown, "", err.Error()
		} else {
			subtotal, priced = subtotal.Add(amount), true
		}
		result.Items = append(result.Items, item)
	}
	fetch := func(service, region, extra string) ([]priceItem, error) {
		filter, err := baseFilter(service, region)
		if err != nil {
			return nil, err
		}
		return p.retailItems(ctx, filter+extra)
	}
	exact := func(label, service, extra, product, meter, unit, region string, multiplier decimal.Decimal) {
		items, err := fetch(service, region, extra)
		rate := decimal.Zero
		if err == nil {
			rate, err = exactRate(items, label, unit, func(item priceItem) bool {
				if service == "Virtual Machines" && item.SKU != "Standard_D8as_v5" {
					return false
				}
				return item.Product == product && item.Meter == meter && item.Region == region
			})
		}
		add(label, rate.Mul(multiplier), "Current retail rate applied to the stated monthly assumption.", err)
	}
	exact("App node ("+location+")", "Virtual Machines", " and armSkuName eq 'Standard_D8as_v5'",
		"Virtual Machines Dasv5 Series", "D8as v5", "1 Hour", location, hours)
	items, err := fetch("Azure Kubernetes Service", location, "")
	for _, charge := range []struct {
		label, meter string
		factor       decimal.Decimal
	}{
		{"AKS Automatic hosted control plane", "Automatic Hosted Control Plane", hours},
		{"AKS Automatic general-purpose vCPU surcharge", "Automatic General Purpose", hours.Mul(decimal.NewFromInt(8))},
	} {
		rate, rateErr := decimal.Zero, err
		if rateErr == nil {
			rate, rateErr = exactRate(items, charge.label, "1 Hour", func(item priceItem) bool {
				return item.Product == "Azure Kubernetes Service - Automatic" && item.Meter == charge.meter && item.Region == location
			})
		}
		add(charge.label, rate.Mul(charge.factor), "Current hourly rate x monthly usage.", rateErr)
	}
	for _, storage := range []struct {
		label, service, product, sku, meter, unit string
		quantity                                  int64
	}{
		{"Blob Hot LRS storage", "Storage", "Blob Storage", "Hot LRS", "Hot LRS Data Stored", "1 GB/Month", 50},
		{"Log Analytics ingestion", "Log Analytics", "Log Analytics", "Analytics Logs", "Analytics Logs Data Ingestion", "1 GB", 5},
		{"PostgreSQL Flexible Server storage", "Azure Database for PostgreSQL", "Azure Database for PostgreSQL Flex Server Storage", "Storage", "Storage Data Stored", "1 GB/Month", 128},
	} {
		items, err := fetch(storage.service, location, " and skuName eq '"+storage.sku+"' and meterName eq '"+storage.meter+"'")
		amount := decimal.Zero
		if err == nil {
			amount, err = tieredRate(items, storage.label, storage.unit, decimal.NewFromInt(storage.quantity), func(item priceItem) bool {
				return item.Product == storage.product && item.SKU == storage.sku && item.Meter == storage.meter && item.Region == location
			})
		}
		add(storage.label, amount, fmt.Sprintf("%d units/month; tiered rate applied; operations excluded.", storage.quantity), err)
	}
	fragment, cores, shapeErr := postgresSKUShape(sku, tier)
	amount := decimal.Zero
	if shapeErr == nil {
		items, err := fetch("Azure Database for PostgreSQL", location, " and contains(productName, '"+fragment+"')")
		shapeErr = err
		if err == nil {
			rate, err := exactRate(items, "PostgreSQL "+sku+" compute", "1 Hour", func(item priceItem) bool {
				return strings.Contains(item.Product, fragment) && item.Meter == "vCore" && item.Region == location
			})
			shapeErr, amount = err, rate.Mul(cores).Mul(hours)
		}
	}
	add("PostgreSQL compute ("+sku+", "+tier+")", amount, "730 hours/month.", shapeErr)
	registry, registryErr := fetch("Container Registry", "", " and armRegionName eq 'Global' and skuName eq 'Basic' and meterName eq 'Basic Registry Unit'")
	rate := decimal.Zero
	if registryErr == nil {
		rate, registryErr = exactRate(registry, "ACR Basic registry", "1/Day", func(item priceItem) bool {
			return item.Product == "Container Registry" && item.SKU == "Basic" && item.Meter == "Basic Registry Unit" && item.Region == "Global"
		})
	}
	add("ACR Basic registry", rate.Mul(decimal.NewFromInt(365)).Div(decimal.NewFromInt(12)), "Current daily rate x 365/12; included storage assumed sufficient.", registryErr)
	if priced {
		result.Subtotal = subtotal.StringFixed(2)
	}
	return result
}
