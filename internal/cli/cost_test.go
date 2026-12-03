package cli

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"strings"
	"testing"

	"github.com/shopspring/decimal"
)

type roundTripFunc func(*http.Request) (*http.Response, error)

func (f roundTripFunc) RoundTrip(req *http.Request) (*http.Response, error) { return f(req) }

func priceResponse(body string) *http.Response {
	return &http.Response{StatusCode: http.StatusOK, Body: io.NopCloser(strings.NewReader(body)), Header: make(http.Header)}
}

func fixturePrice(product, sku, meter, region, unit, price string) priceItem {
	return priceItem{Product: product, SKU: sku, Meter: meter, Region: region, Unit: unit, Price: json.RawMessage(price), Minimum: json.RawMessage("0"), Type: "Consumption", Primary: true, Currency: "USD"}
}

func TestEstimatorExactDecimalPartialSubtotal(t *testing.T) {
	items := []priceItem{
		fixturePrice("Virtual Machines Dasv5 Series", "Standard_D8as_v5", "D8as v5", "westeurope", "1 Hour", "0.42"),
		fixturePrice("Virtual Machines Dasv5 Series Windows", "Standard_D8as_v5", "D8as v5", "westeurope", "1 Hour", "0.9"),
		fixturePrice("Virtual Machines Dasv5 Series", "Standard_D8as_v5 Spot", "D8as v5 Spot", "westeurope", "1 Hour", "0.1"),
		fixturePrice("Azure Kubernetes Service - Automatic", "", "Automatic Hosted Control Plane", "westeurope", "1 Hour", "0.1"),
		fixturePrice("Azure Kubernetes Service - Automatic", "", "Automatic General Purpose", "westeurope", "1 Hour", "0.01"),
		fixturePrice("Blob Storage", "Hot LRS", "Hot LRS Data Stored", "westeurope", "1 GB/Month", "0.02"),
		fixturePrice("Log Analytics", "Analytics Logs", "Analytics Logs Data Ingestion", "westeurope", "1 GB", "2"),
		fixturePrice("Azure Database for PostgreSQL Flex Server Storage", "Storage", "Storage Data Stored", "westeurope", "1 GB/Month", "0.1"),
		fixturePrice("Azure Database for PostgreSQL Flex Server General Purpose Dsv3 Series Compute", "", "vCore", "westeurope", "1 Hour", "0.05"),
		fixturePrice("Container Registry", "Basic", "Basic Registry Unit", "Global", "1/Day", "0.25"),
	}
	calls := 0
	client := &http.Client{Transport: roundTripFunc(func(req *http.Request) (*http.Response, error) {
		calls++
		if req.URL.Host != "prices.azure.com" || req.URL.Query().Get("$filter") == "" {
			t.Errorf("unexpected request %s", req.URL)
		}
		body, err := json.Marshal(map[string]any{"Items": items})
		if err != nil {
			t.Fatal(err)
		}
		return priceResponse(string(body)), nil
	})}
	result := (pricing{client}).estimate(t.Context(), "westeurope", "Standard_D2s_v3", "GeneralPurpose")
	if calls != 7 || result.Subtotal != "542.40" || result.TotalStatus != Unknown || len(result.Exclusions) != 5 {
		t.Fatalf("bad partial estimate: calls=%d %+v", calls, result)
	}
	for _, item := range result.Items {
		if item.Status != Pass {
			t.Errorf("unexpected unpriced item: %+v", item)
		}
		if item.Name == "ACR Basic registry" && item.Monthly != "7.60" {
			t.Fatalf("incorrect daily conversion: %+v", item)
		}
	}
}

func TestPricingPaginationAndUntrustedLinks(t *testing.T) {
	calls := 0
	client := &http.Client{Transport: roundTripFunc(func(*http.Request) (*http.Response, error) {
		calls++
		if calls == 1 {
			return priceResponse(`{"Items":[],"NextPageLink":"https://prices.azure.com/api/retail/prices?skip=1"}`), nil
		}
		return priceResponse(`{"Items":[{"productName":"fixture"}],"NextPageLink":null}`), nil
	})}
	items, err := (pricing{client}).retailItems(t.Context(), "test")
	if err != nil || len(items) != 1 || calls != 2 {
		t.Fatalf("pagination failed: %v %v", items, err)
	}
	for _, link := range []string{"https://example.com/next", "http://prices.azure.com/next", "https://prices.azure.com:8443/next", "https://user@prices.azure.com/next"} {
		calls = 0
		client.Transport = roundTripFunc(func(*http.Request) (*http.Response, error) {
			calls++
			return priceResponse(fmt.Sprintf(`{"Items":[],"NextPageLink":%q}`, link)), nil
		})
		if _, err := (pricing{client}).retailItems(t.Context(), "test"); err == nil || calls != 1 {
			t.Errorf("untrusted pagination followed: %s (%d calls)", link, calls)
		}
	}
}

func TestPricingInvalidAmbiguousAndTieredRates(t *testing.T) {
	item := fixturePrice("fixture", "", "", "", "1 GB", "0.1")
	match := func(priceItem) bool { return true }
	if _, err := exactRate([]priceItem{item, item}, "fixture", "1 GB", match); err == nil {
		t.Fatal("duplicate prices accepted")
	}
	for _, raw := range []string{"null", `"-1"`, `"NaN"`, `"Infinity"`, `"not-a-price"`} {
		bad := item
		bad.Price = json.RawMessage(raw)
		if _, err := exactRate([]priceItem{bad}, "fixture", "1 GB", match); err == nil {
			t.Errorf("invalid price accepted: %s", raw)
		}
	}
	first, second := item, item
	first.Minimum, second.Minimum, second.Price = json.RawMessage("0"), json.RawMessage("3"), json.RawMessage("0.2")
	cost, err := tieredRate([]priceItem{second, first}, "fixture", "1 GB", decimal.NewFromInt(5), match)
	if err != nil || !cost.Equal(decimal.RequireFromString("0.7")) {
		t.Fatalf("tiered price incorrect: %s %v", cost, err)
	}
	if _, err := tieredRate([]priceItem{first, first}, "fixture", "1 GB", decimal.NewFromInt(5), match); err == nil {
		t.Fatal("duplicate tiers accepted")
	}
	if _, _, err := postgresSKUShape("Standard_D2s_v3", "Burstable"); err == nil {
		t.Fatal("mismatched PostgreSQL tier accepted")
	}
}

func TestPricingFailureIsUnknownNotZero(t *testing.T) {
	for _, body := range []string{`{"Items":null}`, `{"Items":[null]}`, `{"Items":[42]}`, `invalid JSON`} {
		client := &http.Client{Transport: roundTripFunc(func(*http.Request) (*http.Response, error) { return priceResponse(body), nil })}
		result := (pricing{client}).estimate(t.Context(), "westeurope", "Standard_D2s_v3", "GeneralPurpose")
		if result.Subtotal != "" || result.TotalStatus != Unknown {
			t.Fatalf("failed API returned a price: %+v", result)
		}
		for _, item := range result.Items {
			if item.Status != Unknown || item.Monthly != "" {
				t.Fatalf("success-shaped failure: %+v", item)
			}
		}
	}
	client := &http.Client{Transport: roundTripFunc(func(*http.Request) (*http.Response, error) {
		t.Fatal("invalid region must not reach network")
		return nil, nil
	})}
	for _, region := range []string{"", "west'europe"} {
		result := (pricing{client}).estimate(t.Context(), region, "Standard_D2s_v3", "GeneralPurpose")
		if len(result.Items) != 1 {
			t.Fatal("missing-region explanation lost")
		}
	}
}

func TestEstimateReportJSONContainsNoHumanPreamble(t *testing.T) {
	app, out, errOut := testApp(t)
	app.client = &http.Client{Transport: roundTripFunc(func(*http.Request) (*http.Response, error) {
		return priceResponse(`{"Items":[]}`), nil
	})}
	code := app.Execute(t.Context(), []string{"estimate", "--location", "westeurope", "--output", "json"})
	var r report
	if code != 0 || json.Unmarshal(out.Bytes(), &r) != nil || errOut.Len() > 0 {
		t.Fatalf("bad JSON estimate: %d %s %s", code, out, errOut)
	}
	if r.Settings[0].Source != "option" || r.Cost == nil || r.Cost.TotalStatus != Unknown || bytes.Contains(out.Bytes(), []byte(banner)) {
		t.Fatalf("bad estimate shape: %+v", r)
	}
}
